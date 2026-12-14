import Foundation

// MARK: - 实时资源监控连接与采集服务

/// 实时服务器资源监控专用服务。
///
/// 职责边界：
/// - 持有本页独立的 `SSHService` 实例，与终端 PTY 会话完全隔离；互不影响断连。
/// - TOFU 决策原样透传给 ViewModel（主线程回调），绝不静默跳过主机密钥校验。
/// - 单次采集走只读 `execute(...)`：命令超时统一收紧到 `sampleTimeoutSeconds`，
///   内部复用 `Utilities/AsyncTimeout.swift` 的 withTimeout 语义，超时映射为 SSHError.timeout。
/// - 进程信号发送：命令由 `ServerMonitorParser.signalCommand` 强类型构造（PID <= 1 硬拦截），
///   配合 HealthCheckService 的「退出码回显 + stderr 捕获」包装校验执行结果。
/// - `stop()`：断开 SSH 并触发本次会话的临时私钥清理器（覆写清零后删除）。
///
/// 注意：全程绝不向任何交互式 stdin / PTY 写入字节，本服务不开启 shell。
@MainActor
final class ServerMonitorService {
    /// 单次采集超时（秒）：超时视为一次错误，轮询循环不悬挂、UI 展示可重试状态。
    static let sampleTimeoutSeconds: TimeInterval = 8

    /// 本页独占的 SSH 连接实例（不复用终端会话）。
    private(set) var ssh: SSHService
    /// TOFU 待确认决策透传回调，由 ViewModel 注入并在主线程触发。
    var onHostKeyDecision: ((HostKeyDecision) -> Void)? { get set }

    init() {
        let service = SSHService(config: SSHService.SSHConfig())
        // 监控页专用命令超时：收紧到 sampleTimeoutSeconds，避免采样悬挂拖住轮询循环。
        self.ssh = service
        ssh.config.commandTimeout = Self.sampleTimeoutSeconds
        ssh.onHostKeyDecision = { [weak self] decision in
            guard let self, !self.isTerminated else { return }
            Task { @MainActor in self.onHostKeyDecision?(decision) }
        }
    }

    /// 建立连接并保存本次凭据（含跳板机链路与临时私钥清理闭包）。
    func establish(target: SSHConnectionTarget, credentials: ServerCredentials, knownHosts: [(host: String, port: Int, fingerprint: String)]) async throws {
        ssh.configureKnownHosts(knownHosts)
        pendingCleanup = credentials.cleanup
        do {
            try await ssh.connect(
                to: target,
                jumps: credentials.jumps,
                password: credentials.password,
                privateKeyPath: credentials.privateKeyPath,
                passphrase: credentials.passphrase
            )
            AppLogger.monitor.debug("Monitor connection established to \(target.host, privacy: .public):\(target.port)")
        } catch {
            // 连接失败：本次会话的临时私钥已无用途，立即清理，杜绝残留。
            let cleanup = pendingCleanup
            pendingCleanup = nil
            cleanup?()
            throw error
        }
    }

    /// 一次合并采样：execute(sampleCommand) + Parser.parseSample；命令级超时保护见 establish 前配置。
    func sample(capturedAt: Date) async throws -> MonitorSample {
        let output = try await ssh.execute(ServerMonitorParser.sampleCommand)
        return ServerMonitorParser.parseSample(output, capturedAt: capturedAt)
    }

    /// 向指定进程发送信号（TERM/KILL 等）：强类型构造命令 + 退出码 / stderr 校验。
    func sendSignal(pid: Int, signal: ProcessSignal) async throws {
        let command = try ServerMonitorParser.signalCommand(pid: pid, signal: signal)
        // 复用健康巡检的 "2>&1; echo @@NX_EXIT:$?" 包装：非零退出与权限不足可见、可本地化反馈。
        let wrapped = HealthCheckService.wrap(command)
        let output = try await ssh.execute(wrapped)
        let split = HealthCheckService.splitExit(output)
        guard (split.exitCode ?? -1) == 0 else {
            AppLogger.monitor.error("Signal \(signal.signalName, privacy: .public) to pid \(pid) failed with exit \(split.exitCode ?? -1)")
            throw ServerMonitorError.signalFailure(detail: split.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        AppLogger.monitor.debug("Sent signal \(signal.signalName, privacy: .public) to pid \(pid)")
    }

    /// 断开连接并清理临时私钥文件。幂等：重复调用只触发一次 cleanup，并终止 TOFU 回调透传。
    func stop() {
        isTerminated = true
        ssh.onHostKeyDecision = nil
        ssh.disconnect()
        let cleanup = pendingCleanup
        pendingCleanup = nil
        cleanup?()
    }

    /// 终止标志：stop() 后不再向上透传 TOFU 回调，防止页面已关闭时的迟到决策。
    private var isTerminated = false

    private var pendingCleanup: (() -> Void)?
}
