import Foundation
import Citadel
import NIOCore
import NIOSSH

// MARK: - 错误与状态

enum SSHError: LocalizedError, Equatable {
    case connectionFailed(String)
    case authenticationFailed(String)
    case commandFailed(String)
    case timeout
    case notConnected
    case invalidConfiguration
    /// Host Key 指纹待用户在 UI 确认（首次或变更），连接已按设计阻断
    case hostKeyPending

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason): return String(localized: "Connection failed: \(reason)", comment: "SSH connection error")
        case .authenticationFailed(let reason): return String(localized: "Authentication failed: \(reason)", comment: "SSH auth error")
        case .commandFailed(let reason): return String(localized: "Command failed: \(reason)", comment: "SSH command error")
        case .timeout: return String(localized: "Connection timed out", comment: "SSH timeout error")
        case .notConnected: return String(localized: "Not connected to server", comment: "SSH not connected error")
        case .invalidConfiguration: return String(localized: "Invalid server configuration", comment: "SSH config error")
        case .hostKeyPending: return String(localized: "Waiting for host key confirmation", comment: "SSH host key pending")
        }
    }
}

enum SessionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int, maxAttempts: Int)
    case error(String)

    var displayText: String {
        switch self {
        case .disconnected: return String(localized: "Disconnected", comment: "SSH session status")
        case .connecting: return String(localized: "Connecting...", comment: "SSH session status")
        case .connected: return String(localized: "Connected", comment: "SSH session status")
        case .reconnecting(let attempt, let max): return String(localized: "Reconnecting (\(attempt)/\(max))...", comment: "SSH reconnection status")
        case .error(let msg): return String(localized: "Error: \(msg)", comment: "SSH error status")
        }
    }
}

/// Host Key TOFU 决策（值类型，跨线程安全传递到主线程）。
enum HostKeyDecision: Sendable, Equatable {
    case newHost(host: String, port: Int, fingerprint: String)
    case changed(host: String, port: Int, previous: String, current: String)
}

/// 一次连接所需的凭据快照，避免后台队列直接持有 SwiftData 对象。
private struct ConnectionParams: Sendable {
    let host: String
    let port: Int
    let username: String
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
}

/// 不含 SwiftData 对象的连接快照，可安全传入批量命令的并发任务。
struct SSHConnectionTarget: Sendable {
    let host: String
    let port: Int
    let username: String
}

// MARK: - PTY 就绪门闩

/// 用锁保护的就绪门闩，消除 startShell 里 continuation 的数据竞争与丢失唤醒。
private final class PTYReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var isReady = false
    private var pendingError: Error?

    func wait() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let error = pendingError {
                lock.unlock()
                cont.resume(throwing: error)
                return
            }
            if isReady {
                lock.unlock()
                cont.resume()
                return
            }
            continuation = cont
            lock.unlock()
        }
    }

    func signalReady() {
        lock.lock()
        isReady = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func signalFailure(_ error: Error) {
        lock.lock()
        pendingError = error
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

// MARK: - SSHService

@Observable
final class SSHService: NSObject, @unchecked Sendable {

    // MARK: @Observable 状态（只在主线程写入）
    private(set) var state: SessionState = .disconnected
    private(set) var isConnected: Bool = false
    private(set) var lastError: String?

    // MARK: 回调（均由主线程调用；由 TerminalViewModel 注入）
    var onUnexpectedDisconnect: (() -> Void)?
    var onHostKeyDecision: ((HostKeyDecision) -> Void)?

    // MARK: 配置
    struct SSHConfig {
        var connectionTimeout: TimeInterval = 10.0
        var commandTimeout: TimeInterval = 30.0
        var keepAliveInterval: TimeInterval = 60.0
        /// 仅用于「测试连接」：跳过 TOFU 阻断（不会写入信任基线）。正式连接恒为 false。
        var trustAllHostKeys: Bool = false
    }
    private let config: SSHConfig

    // MARK: 内部状态（全部由 connectionLock 保护）
    private var client: SSHClient?
    private var ttyWriter: TTYStdinWriter?
    private var ptyTask: Task<Void, Never>?
    private var lastSize: (width: Int, height: Int)?
    private var isIntentionalDisconnect = false
    private let validator = TOFUHostKeyValidator()
    private let connectionLock = NSLock()
    private var connectionParams: ConnectionParams?

    /// 最近一次被 TOFU 阻断的决策。后台任务（健康检查 / 批量 / 隧道）没有 UI 回调，
    /// 连接失败后可读取该值，交由主线程弹出统一确认框。
    private let decisionLock = NSLock()
    private var storedHostKeyDecision: HostKeyDecision?

    var lastHostKeyDecision: HostKeyDecision? {
        decisionLock.lock()
        defer { decisionLock.unlock() }
        return storedHostKeyDecision
    }

    private func storeHostKeyDecision(_ decision: HostKeyDecision?) {
        decisionLock.lock()
        storedHostKeyDecision = decision
        decisionLock.unlock()
    }

    init(config: SSHConfig = SSHConfig()) {
        self.config = config
    }

    deinit {
        ptyTask?.cancel()
    }

    // MARK: - 状态更新（统一回主线程）

    private func applyState(_ newState: SessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state = newState
            self.isConnected = (newState == .connected)
        }
    }

    private func setLastError(_ message: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.lastError = message
        }
    }

    // MARK: - 指纹基线注入（TOFU）

    func configureKnownHosts(_ entries: [(host: String, port: Int, fingerprint: String)]) {
        let fingerprints = Dictionary(uniqueKeysWithValues: entries.map { ("\($0.host):\($0.port)", $0.fingerprint) })
        validator.updateKnownFingerprints(fingerprints)
    }

    /// 用户确认信任后调用：写入基线，下一次连接生效。
    func rememberFingerprint(host: String, port: Int, fingerprint: String) {
        validator.remember(host: host, port: port, fingerprint: fingerprint)
    }

    // MARK: - 连接

    func connect(to server: Server,
                 password: String? = nil,
                 privateKeyPath: String? = nil,
                 passphrase: String? = nil) async throws {
        let target = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)
        try await connect(to: target, password: password, privateKeyPath: privateKeyPath, passphrase: passphrase)
    }

    func connect(to target: SSHConnectionTarget,
                 password: String? = nil,
                 privateKeyPath: String? = nil,
                 passphrase: String? = nil) async throws {
        let params = ConnectionParams(host: target.host,
                                      port: target.port,
                                      username: target.username,
                                      password: password,
                                      privateKeyPath: privateKeyPath,
                                      passphrase: passphrase)
        guard !params.host.isEmpty, params.port > 0, !params.username.isEmpty else {
            applyState(.error(String(localized: "Invalid server configuration", comment: "SSH config error")))
            throw SSHError.invalidConfiguration
        }

        connectionLock.lock()
        if let existingClient = client {
            isIntentionalDisconnect = true
            ptyTask?.cancel()
            ttyWriter = nil
            Task { try? await existingClient.close() }
            client = nil
        }
        connectionParams = params
        connectionLock.unlock()
        storeHostKeyDecision(nil)

        applyState(.connecting)

        do {
            try await performConnect(params)
            applyState(.connected)
            setLastError(nil)
        } catch {
            applyState(.error(error.localizedDescription))
            setLastError(error.localizedDescription)
            throw error
        }
    }

    /// 建立 SSH 连接并进行认证。
    private func performConnect(_ params: ConnectionParams) async throws {
        // TOFU 配置：目标地址在鉴权回调里拿不到，连接前注入。
        validator.setConnectionHost(params.host, port: params.port)
        validator.updateTrustAllHostKeys(config.trustAllHostKeys)
        validator.setOnHostKeyDecision(onHostKeyDecision)

        let authMethod: SSHAuthenticationMethod
        if let privateKeyPath = params.privateKeyPath {
            authMethod = try SSHPrivateKeyLoader.loadPrivateKey(
                from: privateKeyPath,
                passphrase: params.passphrase,
                username: params.username
            )
        } else if let password = params.password {
            authMethod = .passwordBased(username: params.username, password: password)
        } else {
            throw SSHError.authenticationFailed(String(localized: "No credentials provided", comment: "SSH auth error"))
        }

        // Citadel 0.12.1: init 只有四个标签；connectTimeout 是初始化后可写属性。
        var settings = SSHClientSettings(
            host: params.host,
            port: params.port,
            authenticationMethod: { authMethod },
            hostKeyValidator: .custom(validator)
        )
        settings.connectTimeout = TimeAmount.seconds(Int64(config.connectionTimeout))

        do {
            let client = try await SSHClient.connect(to: settings)
            connectionLock.lock()
            self.client = client
            // 新连接已就绪，后续断开视为意外断开（旧连接的抑制标志到此结束）。
            self.isIntentionalDisconnect = false
            connectionLock.unlock()

            // onDisconnect 是 @Sendable () -> Void，无参数。
            // 仅当断开的正是当前 client 时才处理，避免旧连接的延迟回调干扰新会话。
            client.onDisconnect { [weak self] in
                guard let self else { return }
                self.connectionLock.lock()
                let isCurrent = self.client === client
                self.connectionLock.unlock()
                if isCurrent {
                    self.handleUnexpectedDisconnect()
                }
            }
        } catch {
            if let decision = validator.takePendingDecision() {
                storeHostKeyDecision(decision)
                throw SSHError.hostKeyPending
            }
            if error is TOFUValidationError {
                throw SSHError.hostKeyPending
            }
            let message = error.localizedDescription
            let lowered = message.lowercased()
            if lowered.contains("timeout") || lowered.contains("timed out") {
                throw SSHError.timeout
            }
            if lowered.contains("auth") || lowered.contains("password") || lowered.contains("permission denied") {
                throw SSHError.authenticationFailed(message)
            }
            throw SSHError.connectionFailed(message)
        }
    }

    // MARK: - 断开（异步，绝不阻塞主线程）

    func disconnect() {
        connectionLock.lock()
        isIntentionalDisconnect = true
        let client = self.client
        let task = self.ptyTask
        self.client = nil
        self.ttyWriter = nil
        self.ptyTask = nil
        connectionLock.unlock()

        task?.cancel()
        Task {
            try? await client?.close()
            self.applyState(.disconnected)
        }
    }

    // MARK: - 执行命令 / 交互输入（接入 commandTimeout）

    func execute(_ command: String) async throws -> String {
        connectionLock.lock()
        let client = self.client
        connectionLock.unlock()

        guard let client = client else {
            throw SSHError.notConnected
        }

        do {
            let output = try await withTimeout(config.commandTimeout) {
                try await client.executeCommand(command)
            }
            return String(buffer: output)
        } catch {
            if error is TimeoutError {
                throw SSHError.timeout
            }
            throw SSHError.commandFailed(error.localizedDescription)
        }
    }

    /// 仅发送用户真实输入——绝不向 PTY stdin 写任何保活字节。
    func sendInput(_ input: String) {
        connectionLock.lock()
        let writer = self.ttyWriter
        connectionLock.unlock()

        guard let writer = writer else {
            setLastError(String(localized: "Shell not connected", comment: "SSH shell error"))
            return
        }

        Task {
            do {
                // TTYStdinWriter.write 签名为 write(_ buffer: ByteBuffer)，非 inout。
                try await writer.write(ByteBuffer(string: input))
            } catch {
                let message = error.localizedDescription
                AppLogger.ssh.error("Shell write failed: \(message, privacy: .public)")
                setLastError(message)
            }
        }
    }

    func resizeTerminal(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        connectionLock.lock()
        lastSize = (width, height)
        let writer = self.ttyWriter
        connectionLock.unlock()

        if let writer = writer {
            Task {
                try? await writer.changeSize(cols: width, rows: height, pixelWidth: 0, pixelHeight: 0)
            }
        }
    }

    // MARK: - Shell

    func startShell(outputHandler: @escaping (String) -> Void) async throws {
        connectionLock.lock()
        let client = self.client
        let size = self.lastSize
        connectionLock.unlock()

        guard let client = client else {
            throw SSHError.notConnected
        }

        let gate = PTYReadyGate()
        let term = "xterm-256color"
        let width = size?.width ?? 80
        let height = size?.height ?? 24

        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: term,
            terminalCharacterWidth: width,
            terminalRowHeight: height,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )

        let task = Task { [weak self] in
            do {
                // withPTY 的 perform 闭包返回后通道即关闭，所有输出处理都在闭包内完成。
                try await client.withPTY(ptyRequest) { inbound, outbound in
                    // 先放行就绪门闩：即使 self 已释放，startShell 的 wait() 也不会挂死。
                    // signalReady 与写入 ttyWriter 之间没有挂起点，wait() 恢复执行前
                    // ttyWriter 必定已就位。
                    gate.signalReady()
                    guard let self else { return }
                    self.connectionLock.lock()
                    self.ttyWriter = outbound
                    let currentSize = self.lastSize
                    self.connectionLock.unlock()

                    if let currentSize {
                        try? await outbound.changeSize(
                            cols: currentSize.width,
                            rows: currentSize.height,
                            pixelWidth: 0,
                            pixelHeight: 0
                        )
                    }

                    for try await output in inbound {
                        switch output {
                        case .stdout(let buffer):
                            let text = String(buffer: buffer)
                            DispatchQueue.main.async { outputHandler(text) }
                        case .stderr(let buffer):
                            let text = String(buffer: buffer)
                            DispatchQueue.main.async { outputHandler("[ERROR] \(text)") }
                        }
                    }
                }
                self?.handlePTYEnded()
            } catch {
                gate.signalFailure(SSHError.commandFailed(error.localizedDescription))
                self?.handlePTYEnded()
            }
        }

        connectionLock.lock()
        ptyTask = task
        connectionLock.unlock()

        try await gate.wait()
    }

    private func handlePTYEnded() {
        connectionLock.lock()
        ptyTask = nil
        ttyWriter = nil
        let intentional = isIntentionalDisconnect
        connectionLock.unlock()

        if !intentional {
            handleUnexpectedDisconnect()
        }
    }

    // MARK: - 连接活性监测（绝不写 stdin）

    private func handleUnexpectedDisconnect() {
        connectionLock.lock()
        let wasConnected = self.client != nil
        ptyTask?.cancel()
        ptyTask = nil
        ttyWriter = nil
        client = nil
        connectionLock.unlock()

        if wasConnected {
            applyState(.disconnected)
            DispatchQueue.main.async { [weak self] in
                self?.onUnexpectedDisconnect?()
            }
        }
    }
}

// MARK: - Helper Extensions

/// Simple timeout helper
private func withTimeout<T: Sendable>(
    _ interval: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            throw TimeoutError()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

private struct TimeoutError: Error {}
