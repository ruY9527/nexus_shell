import Foundation
import SwiftData

/// Docker 与 systemd 轻量运维面板状态编排。
@MainActor
@Observable
final class ServiceControlViewModel {
    let server: Server
    var selectedTab: ServiceControlTab = .docker
    var searchText: String = ""
    var isLoading: Bool = false
    var isPerformingAction: Bool = false
    var snapshot: ServiceControlSnapshot?
    var errorMessage: String?
    var actionFeedback: String?
    var actionError: String?
    var pendingHostKey: HostKeyDecision?

    // 日志弹窗状态
    var logTitle: String?
    var logContent: String = ""
    var isLoadingLogs: Bool = false

    private var modelContext: ModelContext?
    private var service: ServiceControlService?
    private var isActive = false

    init(server: Server) {
        self.server = server
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var filteredContainers: [DockerContainerItem] {
        let items = snapshot?.containers ?? []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.name.lowercased().contains(query) ||
            $0.image.lowercased().contains(query) ||
            $0.id.lowercased().contains(query)
        }
    }

    var filteredUnits: [SystemdUnitItem] {
        let items = snapshot?.units ?? []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.name.lowercased().contains(query) ||
            $0.description.lowercased().contains(query)
        }
    }

    // MARK: - 生命周期与刷新

    func start() async {
        isActive = true
        await connectAndRefresh()
    }

    func stop() {
        isActive = false
        service?.stop()
        service = nil
    }

    func refresh() async {
        guard let service else {
            await connectAndRefresh()
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await service.fetchSnapshot()
            guard isActive else { return }
            snapshot = result
            autoSelectAvailableTab(for: result)
        } catch {
            guard isActive else { return }
            AppLogger.services.error("Service snapshot refresh failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func connectAndRefresh() async {
        service?.stop()
        service = nil
        guard let modelContext else {
            errorMessage = String(localized: "Missing data context", comment: "Monitor error")
            return
        }

        isLoading = true
        errorMessage = nil
        let controlService = ServiceControlService()
        controlService.onHostKeyDecision = { [weak self] decision in
            guard let self else { return }
            self.pendingHostKey = decision
        }
        self.service = controlService

        do {
            let allServers = try modelContext.fetch(FetchDescriptor<Server>())
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
                .map { (host: $0.host, port: $0.port, fingerprint: $0.fingerprint) }
            let credentials = try ServerCredentialBuilder.build(
                for: server,
                allServers: allServers,
                modelContext: modelContext,
                keyPrefix: "services"
            )
            let target = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)
            try await controlService.establish(target: target, credentials: credentials, knownHosts: knownHosts)
            let result = try await controlService.fetchSnapshot()
            guard isActive else {
                controlService.stop()
                self.service = nil
                return
            }
            snapshot = result
            autoSelectAvailableTab(for: result)
        } catch {
            controlService.stop()
            self.service = nil
            if pendingHostKey == nil {
                AppLogger.services.error("Service control connect failed: \(error.localizedDescription, privacy: .public)")
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    private func autoSelectAvailableTab(for result: ServiceControlSnapshot) {
        if selectedTab == .docker && !result.dockerAvailable && result.systemdAvailable {
            selectedTab = .systemd
        } else if selectedTab == .systemd && !result.systemdAvailable && result.dockerAvailable {
            selectedTab = .docker
        }
    }

    // MARK: - TOFU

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
            AppLogger.database.error("Service control failed to persist known host: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error")
            return
        }

        pendingHostKey = nil
        await connectAndRefresh()
    }

    func rejectHostKey() {
        pendingHostKey = nil
        service?.stop()
        service = nil
        errorMessage = String(localized: "Host key rejected. Connection blocked.", comment: "Monitor host key rejected")
    }

    // MARK: - 受控操作与日志

    func runDockerAction(_ action: ServiceControlAction, on container: DockerContainerItem) async {
        guard let service else { return }
        isPerformingAction = true
        defer { isPerformingAction = false }
        do {
            try await service.performDockerAction(id: container.id, action: action)
            HapticManager.notification(.success)
            actionFeedback = String(localized: "\(action.rawValue.capitalized) completed for \(container.name)", comment: "Service action completed")
            await refresh()
        } catch {
            HapticManager.notification(.error)
            actionError = error.localizedDescription
        }
    }

    func runSystemdAction(_ action: ServiceControlAction, on unit: SystemdUnitItem) async {
        guard let service else { return }
        isPerformingAction = true
        defer { isPerformingAction = false }
        do {
            try await service.performSystemdAction(unit: unit.name, action: action)
            HapticManager.notification(.success)
            actionFeedback = String(localized: "\(action.rawValue.capitalized) completed for \(unit.name)", comment: "Service action completed")
            await refresh()
        } catch {
            HapticManager.notification(.error)
            actionError = error.localizedDescription
        }
    }

    func loadDockerLogs(for container: DockerContainerItem) async {
        guard let service else { return }
        logTitle = container.name
        logContent = ""
        isLoadingLogs = true
        defer { isLoadingLogs = false }
        do {
            logContent = try await service.fetchDockerLogs(id: container.id)
        } catch {
            logContent = error.localizedDescription
        }
    }

    func loadSystemdLogs(for unit: SystemdUnitItem) async {
        guard let service else { return }
        logTitle = unit.name
        logContent = ""
        isLoadingLogs = true
        defer { isLoadingLogs = false }
        do {
            logContent = try await service.fetchSystemdLogs(unit: unit.name)
        } catch {
            logContent = error.localizedDescription
        }
    }

    func dismissLogs() {
        logTitle = nil
        logContent = ""
    }
}
