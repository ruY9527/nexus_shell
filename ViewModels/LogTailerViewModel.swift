import Foundation
import SwiftData

/// 独立日志尾随查看器状态编排。
/// 使用独立 `SSHService` 只读轮询 `tail -n` / `journalctl -u`，不干扰终端 PTY。
@MainActor
@Observable
final class LogTailerViewModel {
    let server: Server
    var mode: LogTailMode = .file
    var filePath: String = "/var/log/syslog"
    var unitName: String = "nginx.service"
    var filterText: String = ""
    var isPaused: Bool = false
    var isLoading: Bool = false
    var lines: [String] = []
    var lastUpdated: Date?
    var errorMessage: String?
    var pendingHostKey: HostKeyDecision?
    var exportData: Data?
    var exportFilename: String = "server.log"

    private var modelContext: ModelContext?
    private var ssh: SSHService?
    private var pendingCleanup: (() -> Void)?
    private var pollingTask: Task<Void, Never>?
    private var isActive: Bool = false

    private static let pollIntervalNanos: UInt64 = 3_000_000_000

    init(server: Server) {
        self.server = server
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var currentSource: LogTailSource {
        switch mode {
        case .file: return .file(path: filePath)
        case .journald: return .journald(unit: unitName)
        }
    }

    var filteredLines: [String] {
        LogTailerParser.filterLines(lines, query: filterText)
    }

    // MARK: - 生命周期

    func start() async {
        isActive = true
        await connectAndLoad()
    }

    func stop() {
        isActive = false
        pollingTask?.cancel()
        pollingTask = nil
        disconnectSSH()
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            pollingTask?.cancel()
            pollingTask = nil
        } else {
            startPollingLoop()
        }
    }

    func applySourceAndReload() async {
        errorMessage = nil
        if ssh == nil {
            await connectAndLoad()
        } else {
            await fetchOnce()
            if !isPaused { startPollingLoop() }
        }
    }

    func refreshNow() async {
        if ssh == nil {
            await connectAndLoad()
        } else {
            await fetchOnce()
        }
    }

    func prepareExport() {
        let content = filteredLines.joined(separator: "\n") + "\n"
        exportData = Data(content.utf8)
        let safeName = server.name.replacingOccurrences(of: " ", with: "_")
        exportFilename = "\(safeName)-\(Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))).log"
    }

    // MARK: - 连接与 TOFU

    private func disconnectSSH() {
        ssh?.onHostKeyDecision = nil
        ssh?.disconnect()
        ssh = nil
        let cleanup = pendingCleanup
        pendingCleanup = nil
        cleanup?()
    }

    private func connectAndLoad() async {
        pollingTask?.cancel()
        pollingTask = nil
        disconnectSSH()

        guard let modelContext else {
            errorMessage = String(localized: "Missing data context", comment: "Monitor error")
            return
        }

        isLoading = true
        errorMessage = nil
        let service = SSHService(config: SSHService.SSHConfig())
        service.config.commandTimeout = 10
        service.onHostKeyDecision = { [weak self] decision in
            guard let self, self.isActive else { return }
            Task { @MainActor in self.pendingHostKey = decision }
        }
        self.ssh = service

        do {
            let allServers = try modelContext.fetch(FetchDescriptor<Server>())
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
                .map { (host: $0.host, port: $0.port, fingerprint: $0.fingerprint) }
            let credentials = try ServerCredentialBuilder.build(
                for: server,
                allServers: allServers,
                modelContext: modelContext,
                keyPrefix: "logtail"
            )
            pendingCleanup = credentials.cleanup
            service.configureKnownHosts(knownHosts)
            let target = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)
            try await service.connect(
                to: target,
                jumps: credentials.jumps,
                password: credentials.password,
                privateKeyPath: credentials.privateKeyPath,
                passphrase: credentials.passphrase
            )
            guard isActive else {
                disconnectSSH()
                isLoading = false
                return
            }
            await fetchOnce()
            if !isPaused { startPollingLoop() }
        } catch {
            disconnectSSH()
            if pendingHostKey == nil {
                AppLogger.services.error("Log tailer connect failed: \(error.localizedDescription, privacy: .public)")
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    func trustHostKeyAndReconnect(_ decision: HostKeyDecision) async {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }

        guard let modelContext else {
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error")
            return
        }

        do {
            let targetHost = host
            let targetPort = port
            let existing = try modelContext.fetch(
                FetchDescriptor<KnownHost>(predicate: #Predicate { $0.host == targetHost && $0.port == targetPort })
            ).first
            if let existing {
                existing.fingerprint = fingerprint
                existing.lastSeenAt = Date()
            } else {
                modelContext.insert(KnownHost(host: host, port: port, fingerprint: fingerprint))
            }
            try modelContext.save()
        } catch {
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error")
            return
        }

        pendingHostKey = nil
        await connectAndLoad()
    }

    func rejectHostKey() {
        pendingHostKey = nil
        disconnectSSH()
        errorMessage = String(localized: "Host key rejected. Connection blocked.", comment: "Monitor host key rejected")
    }

    // MARK: - 轮询采样

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isActive, !self.isPaused {
                try? await Task.sleep(nanoseconds: Self.pollIntervalNanos)
                guard !Task.isCancelled, self.isActive, !self.isPaused else { break }
                await self.fetchOnce()
            }
        }
    }

    private func fetchOnce() async {
        guard let ssh else { return }
        do {
            let cmd = try LogTailerParser.command(for: currentSource)
            let output = try await ssh.execute(cmd)
            guard isActive else { return }
            lines = LogTailerParser.splitLines(output)
            lastUpdated = Date()
            errorMessage = nil
        } catch {
            guard isActive, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}
