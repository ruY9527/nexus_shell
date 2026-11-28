import Foundation
@preconcurrency import NMSSH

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
enum HostKeyDecision: Sendable {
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

    // MARK: 并发保护
    /// 专用串行队列：所有 NMSSHSession / NMSSHChannel 操作在此串行执行。
    private let sshQueue = DispatchQueue(label: "com.nexusshell.ssh", qos: .userInitiated)
    /// 保护元数据（闭包、指纹表、参数快照、尺寸、重试计数），避免 delegate 线程与主线程 data race。
    private let metadataLock = NSLock()

    // 仅在 sshQueue 上访问
    private var session: NMSSHSession?
    private var shellChannel: NMSSHChannel?
    private var keepAliveTimer: DispatchSourceTimer?

    // 由 metadataLock 保护
    private var _outputHandler: ((String) -> Void)?
    private var _connectionParams: ConnectionParams?
    private var _knownFingerprints: [String: String] = [:]
    private var _lastSize: (width: Int, height: Int)?
    /// 指纹被阻断时记录待确认决策，供 performConnect 判定失败原因
    private var _pendingHostKey: HostKeyDecision?

    private var outputHandler: ((String) -> Void)? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _outputHandler }
        set { metadataLock.lock(); _outputHandler = newValue; metadataLock.unlock() }
    }
    private var connectionParams: ConnectionParams? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _connectionParams }
        set { metadataLock.lock(); _connectionParams = newValue; metadataLock.unlock() }
    }
    private var lastSize: (width: Int, height: Int)? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _lastSize }
        set { metadataLock.lock(); _lastSize = newValue; metadataLock.unlock() }
    }

    init(config: SSHConfig = SSHConfig()) {
        self.config = config
        super.init()
    }

    deinit {
        keepAliveTimer?.cancel()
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
        metadataLock.lock()
        _knownFingerprints = Dictionary(uniqueKeysWithValues: entries.map { ("\($0.host):\($0.port)", $0.fingerprint) })
        metadataLock.unlock()
    }

    /// 用户确认信任后调用：写入基线，下一次连接生效。
    func rememberFingerprint(host: String, port: Int, fingerprint: String) {
        metadataLock.lock()
        _knownFingerprints["\(host):\(port)"] = fingerprint
        _pendingHostKey = nil
        metadataLock.unlock()
    }

    private func trustedFingerprint(for key: String) -> String? {
        metadataLock.lock()
        defer { metadataLock.unlock() }
        return _knownFingerprints[key]
    }

    private func setPendingHostKey(_ decision: HostKeyDecision?) {
        metadataLock.lock()
        _pendingHostKey = decision
        metadataLock.unlock()
    }

    private func takePendingHostKey() -> HostKeyDecision? {
        metadataLock.lock()
        defer { metadataLock.unlock() }
        let value = _pendingHostKey
        _pendingHostKey = nil
        return value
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

        connectionParams = params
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

    /// 在 sshQueue 上完成 socket + 认证（同步阻塞调用包进 continuation）。
    private func performConnect(_ params: ConnectionParams) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sshQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SSHError.notConnected)
                    return
                }

                let session = NMSSHSession(host: params.host, port: params.port, andUsername: params.username)
                session.timeout = NSNumber(value: self.config.connectionTimeout)
                session.delegate = self
                session.connect()

                guard session.isConnected else {
                    // 若因 Host Key 未确认而阻断，返回专门错误，避免误报"连接失败"
                    let pending = self.takePendingHostKey()
                    if pending != nil {
                        continuation.resume(throwing: SSHError.hostKeyPending)
                    } else {
                        continuation.resume(throwing: SSHError.connectionFailed(
                            String(localized: "Could not connect to \(params.host):\(params.port)", comment: "SSH connection detail")))
                    }
                    return
                }

                if let privateKeyPath = params.privateKeyPath {
                    // 私钥场景：andPassword 即私钥 Passphrase
                    _ = session.authenticate(byPublicKey: nil, privateKey: privateKeyPath, andPassword: params.passphrase)
                } else if let password = params.password {
                    _ = session.authenticate(byPassword: password)
                }

                guard session.isAuthorized else {
                    session.disconnect()
                    continuation.resume(throwing: SSHError.authenticationFailed(
                        String(localized: "Invalid credentials for \(params.username)", comment: "SSH auth detail")))
                    return
                }

                self.session = session
                self.startKeepAlive()
                continuation.resume()
            }
        }
    }

    // MARK: - 断开（异步，绝不阻塞主线程）

    func disconnect() {
        // 强持有到串行清理完成，避免局部服务在异步断连前释放。
        sshQueue.async {
            self.stopKeepAlive()
            self.shellChannel?.closeShell()
            self.session?.disconnect()
            self.shellChannel = nil
            self.session = nil
            self.applyState(.disconnected)
        }
    }

    // MARK: - 执行命令 / 交互输入（接入 commandTimeout）

    func execute(_ command: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            sshQueue.async { [weak self] in
                guard let self, let session = self.session, session.isConnected else {
                    continuation.resume(throwing: SSHError.notConnected)
                    return
                }
                var error: NSError?
                let response: String? = session.channel.execute(command,
                                                               error: &error,
                                                               timeout: NSNumber(value: self.config.commandTimeout))
                if let error {
                    continuation.resume(throwing: SSHError.commandFailed(error.localizedDescription))
                } else {
                    continuation.resume(returning: response ?? "")
                }
            }
        }
    }

    func sendInput(_ input: String) {
        sshQueue.async { [weak self] in
            guard let self, let channel = self.shellChannel else {
                self?.setLastError(String(localized: "Shell not connected", comment: "SSH shell error"))
                return
            }
            var error: NSError?
            let success = channel.write(input, error: &error, timeout: NSNumber(value: self.config.commandTimeout))
            if !success || error != nil {
                let message = error?.localizedDescription ?? String(localized: "Write failed", comment: "SSH write error")
                AppLogger.ssh.error("Shell write failed: \(message, privacy: .public)")
                self.setLastError(message)
            }
        }
    }

    func resizeTerminal(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        sshQueue.async { [weak self] in
            guard let self else { return }
            self.lastSize = (width, height)
            _ = self.shellChannel?.requestSizeWidth(UInt(width), height: UInt(height))
        }
    }

    // MARK: - Shell

    func startShell(outputHandler: @escaping (String) -> Void) async throws {
        self.outputHandler = outputHandler

        try await withCheckedThrowingContinuation { continuation in
            sshQueue.async { [weak self] in
                guard let self, let session = self.session, session.isConnected else {
                    continuation.resume(throwing: SSHError.notConnected)
                    return
                }
                let channel = NMSSHChannel(session: session)
                channel.requestPty = true
                channel.delegate = self
                do {
                    try channel.startShell()
                    self.shellChannel = channel
                    // 连接建立后立即同步一次 PTY 尺寸
                    if let size = self.lastSize {
                        _ = channel.requestSizeWidth(UInt(size.width), height: UInt(size.height))
                    }
                    continuation.resume()
                } catch {
                    AppLogger.ssh.error("Failed to start shell: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(throwing: SSHError.commandFailed(
                        String(localized: "Failed to start shell", comment: "SSH shell error")))
                }
            }
        }
    }

    // MARK: - 连接活性监测（绝不写 stdin）

    private func startKeepAlive() {
        stopKeepAlive()
        let timer = DispatchSource.makeTimerSource(queue: sshQueue)
        timer.schedule(deadline: .now() + config.keepAliveInterval, repeating: config.keepAliveInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // 只检测连接活性；不向 shellChannel 写任何字节（避免破坏 vim/nano/top）
            guard self.session?.isConnected == true else {
                self.handleUnexpectedDisconnect()
                return
            }
        }
        timer.resume()
        keepAliveTimer = timer
    }

    private func stopKeepAlive() {
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
    }

    // MARK: - 意外断线与自动重连

    private func handleUnexpectedDisconnect() {
        // 调用方保证在 sshQueue 上下文
        stopKeepAlive()
        shellChannel?.closeShell()
        shellChannel = nil
        session = nil
        applyState(.disconnected)
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedDisconnect?()
        }
    }
}

// MARK: - NMSSHChannelDelegate（输出回到主线程）

extension SSHService: NMSSHChannelDelegate {
    func channel(_ channel: NMSSHChannel, didReadData message: String) {
        let handler = outputHandler
        DispatchQueue.main.async { handler?(message) }
    }

    func channel(_ channel: NMSSHChannel, didReadError error: String) {
        let handler = outputHandler
        DispatchQueue.main.async { handler?("[ERROR] \(error)") }
    }

    func channelDidClose(_ channel: NMSSHChannel) {
        sshQueue.async { [weak self] in
            guard let self, self.shellChannel === channel else { return }
            self.handleUnexpectedDisconnect()
        }
    }
}

// MARK: - NMSSHSessionDelegate（Host Key TOFU）

extension SSHService: NMSSHSessionDelegate {
    func session(_ session: NMSSHSession, shouldConnectToHostWithFingerprint fingerprint: String) -> Bool {
        let host = connectionParams?.host ?? "unknown"
        let port = connectionParams?.port ?? 0
        let key = "\(host):\(port)"

        if config.trustAllHostKeys { return true }

        if let known = trustedFingerprint(for: key) {
            if known == fingerprint { return true }
            // 指纹变更：默认阻断，强警告 MITM 风险
            let decision = HostKeyDecision.changed(host: host, port: port, previous: known, current: fingerprint)
            setPendingHostKey(decision)
            DispatchQueue.main.async { [weak self] in
                self?.onHostKeyDecision?(decision)
            }
            return false
        }

        // 首次连接：阻断并向 UI 请求确认
        let decision = HostKeyDecision.newHost(host: host, port: port, fingerprint: fingerprint)
        setPendingHostKey(decision)
        DispatchQueue.main.async { [weak self] in
            self?.onHostKeyDecision?(decision)
        }
        return false
    }

    func session(_ session: NMSSHSession, didDisconnectWithError error: Error?) {
        sshQueue.async { [weak self] in
            guard let self, self.session === session else { return }
            if let error {
                AppLogger.ssh.error("Unexpected session disconnect: \(error.localizedDescription, privacy: .public)")
            }
            self.handleUnexpectedDisconnect()
        }
    }
}
