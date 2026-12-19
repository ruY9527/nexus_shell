import Foundation

/// Docker 与 systemd 轻量运维连接服务（独立于终端 PTY）。
@MainActor
final class ServiceControlService {
    static let commandTimeoutSeconds: TimeInterval = 12

    private(set) var ssh: SSHService
    var onHostKeyDecision: ((HostKeyDecision) -> Void)?
    private var isTerminated = false
    private var pendingCleanup: (() -> Void)?

    init() {
        let service = SSHService(config: SSHService.SSHConfig())
        service.config.commandTimeout = Self.commandTimeoutSeconds
        self.ssh = service
        ssh.onHostKeyDecision = { [weak self] decision in
            guard let self, !self.isTerminated else { return }
            Task { @MainActor in self.onHostKeyDecision?(decision) }
        }
    }

    func establish(
        target: SSHConnectionTarget,
        credentials: ServerCredentials,
        knownHosts: [(host: String, port: Int, fingerprint: String)]
    ) async throws {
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
            AppLogger.services.debug("Service control connected to \(target.host, privacy: .public):\(target.port)")
        } catch {
            let cleanup = pendingCleanup
            pendingCleanup = nil
            cleanup?()
            throw error
        }
    }

    func fetchSnapshot() async throws -> ServiceControlSnapshot {
        let output = try await ssh.execute(ServiceControlParser.snapshotCommand)
        return ServiceControlParser.parseSnapshot(output, capturedAt: Date())
    }

    func performDockerAction(id: String, action: ServiceControlAction) async throws {
        let cmd = try ServiceControlParser.dockerActionCommand(id: id, action: action)
        try await executeChecked(cmd)
    }

    func fetchDockerLogs(id: String, tail: Int = ServiceControlParser.defaultLogLines) async throws -> String {
        let cmd = try ServiceControlParser.dockerLogsCommand(id: id, tail: tail)
        return try await ssh.execute(cmd)
    }

    func performSystemdAction(unit: String, action: ServiceControlAction) async throws {
        let cmd = try ServiceControlParser.systemdActionCommand(unit: unit, action: action)
        try await executeChecked(cmd)
    }

    func fetchSystemdLogs(unit: String, tail: Int = ServiceControlParser.defaultLogLines) async throws -> String {
        let cmd = try ServiceControlParser.systemdLogsCommand(unit: unit, tail: tail)
        return try await ssh.execute(cmd)
    }

    private func executeChecked(_ command: String) async throws {
        let wrapped = HealthCheckService.wrap(command)
        let output = try await ssh.execute(wrapped)
        let split = HealthCheckService.splitExit(output)
        guard (split.exitCode ?? -1) == 0 else {
            let detail = split.output.trimmingCharacters(in: .whitespacesAndNewlines)
            AppLogger.services.error("Service command failed with exit \(split.exitCode ?? -1)")
            throw ServiceControlError.commandFailure(detail)
        }
    }

    func stop() {
        isTerminated = true
        ssh.onHostKeyDecision = nil
        ssh.disconnect()
        let cleanup = pendingCleanup
        pendingCleanup = nil
        cleanup?()
    }
}
