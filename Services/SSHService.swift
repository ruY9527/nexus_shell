import Foundation
import Citadel
import NIOCore
import NIOSSH

// MARK: - SSHService

/// SSH 会话核心：状态、连接建立、断开、命令执行与终端尺寸。
///
/// 拆分说明（单文件 ≤ 350 行）：
/// - `SSHServiceTypes.swift`：错误 / 状态 / 连接快照 / PTY 门闩
/// - `SSHService+Connect.swift`：认证方式与逐跳跳板机建链
/// - `SSHService+Shell.swift`：交互式 PTY 会话
/// - `SSHService+Liveness.swift`：连接活性探活（绝不写 stdin）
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
    /// 以下存储属性声明为 internal，仅供本模块内的 `SSHService+*.swift` 扩展访问。
    let config: SSHConfig

    // MARK: 内部状态（全部由 connectionLock 保护）
    var client: SSHClient?
    /// 跳板机链路的中间 SSHClient（最外层→最近），断开目标连接时必须一并关闭。
    var jumpClients: [SSHClient] = []
    var ttyWriter: TTYStdinWriter?
    var ptyTask: Task<Void, Never>?
    var keepAliveTask: Task<Void, Never>?
    var lastSize: (width: Int, height: Int)?
    var isIntentionalDisconnect = false
    let validator = TOFUHostKeyValidator()
    let connectionLock = NSLock()
    var connectionParams: ConnectionParams?

    /// 最近一次被 TOFU 阻断的决策。后台任务（健康检查 / 批量 / 隧道）没有 UI 回调，
    /// 连接失败后可读取该值，交由主线程弹出统一确认框。
    private let decisionLock = NSLock()
    private var storedHostKeyDecision: HostKeyDecision?

    var lastHostKeyDecision: HostKeyDecision? {
        decisionLock.lock()
        defer { decisionLock.unlock() }
        return storedHostKeyDecision
    }

    func storeHostKeyDecision(_ decision: HostKeyDecision?) {
        decisionLock.lock()
        storedHostKeyDecision = decision
        decisionLock.unlock()
    }

    init(config: SSHConfig = SSHConfig()) {
        self.config = config
    }

    deinit {
        ptyTask?.cancel()
        keepAliveTask?.cancel()
    }

    // MARK: - 状态更新（统一回主线程）

    func applyState(_ newState: SessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state = newState
            self.isConnected = (newState == .connected)
        }
    }

    func setLastError(_ message: String?) {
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
                 jumps: [SSHJumpTarget] = [],
                 password: String? = nil,
                 privateKeyPath: String? = nil,
                 passphrase: String? = nil) async throws {
        let target = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)
        try await connect(to: target, jumps: jumps, password: password,
                          privateKeyPath: privateKeyPath, passphrase: passphrase)
    }

    func connect(to target: SSHConnectionTarget,
                 jumps: [SSHJumpTarget] = [],
                 password: String? = nil,
                 privateKeyPath: String? = nil,
                 passphrase: String? = nil) async throws {
        let params = ConnectionParams(host: target.host,
                                      port: target.port,
                                      username: target.username,
                                      password: password,
                                      privateKeyPath: privateKeyPath,
                                      passphrase: passphrase,
                                      jumps: jumps)
        guard !params.host.isEmpty, params.port > 0, !params.username.isEmpty else {
            applyState(.error(String(localized: "Invalid server configuration", comment: "SSH config error")))
            throw SSHError.invalidConfiguration
        }
        for hop in jumps where hop.connection.host.isEmpty || hop.connection.port <= 0 || hop.connection.username.isEmpty {
            applyState(.error(String(localized: "Invalid jump host configuration", comment: "SSH jump host config error")))
            throw SSHError.invalidConfiguration
        }

        connectionLock.lock()
        let previousClient = client
        let previousJumps = jumpClients
        if previousClient != nil || !previousJumps.isEmpty {
            isIntentionalDisconnect = true
            ptyTask?.cancel()
            ttyWriter = nil
            client = nil
            jumpClients = []
            let targets = ([previousClient] + previousJumps).compactMap { $0 }
            Task {
                for existing in targets { try? await existing.close() }
            }
        }
        connectionParams = params
        connectionLock.unlock()
        storeHostKeyDecision(nil)

        applyState(.connecting)

        do {
            try await performConnect(params)
            applyState(.connected)
            setLastError(nil)
            startLivenessProbe()
        } catch {
            applyState(.error(error.localizedDescription))
            setLastError(error.localizedDescription)
            throw error
        }
    }

    // MARK: - 断开（异步，绝不阻塞主线程）

    func disconnect() {
        stopLivenessProbe()
        connectionLock.lock()
        isIntentionalDisconnect = true
        let client = self.client
        let hops = self.jumpClients
        let task = self.ptyTask
        self.client = nil
        self.jumpClients = []
        self.ttyWriter = nil
        self.ptyTask = nil
        connectionLock.unlock()

        task?.cancel()
        Task {
            try? await client?.close()
            for hop in hops { try? await hop.close() }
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
            if error is AsyncTimeoutError {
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

    // MARK: - 意外断开

    func handleUnexpectedDisconnect() {
        stopLivenessProbe()
        connectionLock.lock()
        let wasConnected = self.client != nil
        let hops = self.jumpClients
        ptyTask?.cancel()
        ptyTask = nil
        ttyWriter = nil
        client = nil
        jumpClients = []
        connectionLock.unlock()

        if !hops.isEmpty {
            Task {
                for hop in hops { try? await hop.close() }
            }
        }
        if wasConnected {
            applyState(.disconnected)
            DispatchQueue.main.async { [weak self] in
                self?.onUnexpectedDisconnect?()
            }
        }
    }
}
