import Foundation
import SwiftData

/// 健康巡检页面状态：选中目标、并发巡检、进度与 TOFU 待确认。
@MainActor
@Observable
final class HealthCheckViewModel {
    /// 服务器 UUID → 最近一次巡检结果
    var results: [UUID: HealthCheckResult] = [:]
    var selectedServerIDs: Set<UUID> = []
    var isRunning = false
    var completedCount = 0
    var totalCount = 0
    var errorMessage: String?
    /// 巡检过程中被 TOFU 阻断的服务器，确认信任后可一键重跑。
    var pendingHostKey: HostKeyDecision?
    private var pendingServerID: UUID?
    private let modelContext: ModelContext
    private var runTask: Task<Void, Never>?

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    // MARK: - 选择

    func status(for serverID: UUID) -> HealthCheckStatus {
        results[serverID]?.status ?? .notChecked
    }

    func result(for serverID: UUID) -> HealthCheckResult? {
        results[serverID]
    }

    func toggle(_ server: Server) {
        if selectedServerIDs.contains(server.id) {
            selectedServerIDs.remove(server.id)
        } else {
            selectedServerIDs.insert(server.id)
        }
    }

    func selectAll(_ servers: [Server]) {
        selectedServerIDs = Set(servers.map(\.id))
    }

    func deselectAll() {
        selectedServerIDs.removeAll()
    }

    /// 按分组一键勾选 / 反选。
    func toggle(group: ServerGroup?, servers: [Server]) {
        let members = servers.filter { $0.groupId == group?.id }
        guard !members.isEmpty else { return }
        let memberIDs = Set(members.map(\.id))
        if memberIDs.isSubset(of: selectedServerIDs) {
            selectedServerIDs.subtract(memberIDs)
        } else {
            selectedServerIDs.formUnion(memberIDs)
        }
    }

    /// 按标签一键勾选 / 反选。
    func toggle(tag: String, servers: [Server]) {
        let members = servers.filter { $0.tags.contains(tag) }
        guard !members.isEmpty else { return }
        let memberIDs = Set(members.map(\.id))
        if memberIDs.isSubset(of: selectedServerIDs) {
            selectedServerIDs.subtract(memberIDs)
        } else {
            selectedServerIDs.formUnion(memberIDs)
        }
    }

    // MARK: - 规则

    func rules(for serverID: UUID) -> [HealthCheckRule.Snapshot] {
        guard let all = try? modelContext.fetch(FetchDescriptor<HealthCheckRule>(sortBy: [SortDescriptor(\.createdAt)])) else {
            return []
        }
        if all.isEmpty {
            seedDefaultRulesIfNeeded(all)
        }
        let refreshed = (try? modelContext.fetch(FetchDescriptor<HealthCheckRule>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return refreshed.filter { $0.applies(to: serverID) }.map(\.snapshot)
    }

    private func seedDefaultRulesIfNeeded(_ existing: [HealthCheckRule]) {
        guard existing.isEmpty else { return }
        let presets = HealthCheckRule.defaultPresets
        for preset in presets { modelContext.insert(preset) }
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to seed health check rules: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 巡检

    func start(servers: [Server]) {
        guard !isRunning else { return }
        let selected = servers.filter { selectedServerIDs.contains($0.id) }
        guard !selected.isEmpty else {
            errorMessage = String(localized: "Select at least one server", comment: "Health check empty selection")
            return
        }
        isRunning = true
        completedCount = 0
        totalCount = selected.count
        errorMessage = nil
        runTask = Task { [weak self] in
            await self?.performRun(servers: selected)
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
    }

    private func performRun(servers: [Server]) async {
        var cleanupHandlers: [() -> Void] = []
        defer {
            cleanupHandlers.forEach { $0() }
            isRunning = false
            runTask = nil
        }

        var targets: [HealthCheckService.Target] = []
        var immediateResults: [HealthCheckResult] = []
        let knownFingerprints: [String: String]
        do {
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
            knownFingerprints = Dictionary(
                knownHosts.map { ("\($0.host):\($0.port)", $0.fingerprint) },
                uniquingKeysWith: { first, _ in first }
            )
        } catch {
            AppLogger.database.error("Health check host trust lookup failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to prepare health check", comment: "Health check preparation error")
                + ": " + error.localizedDescription
            return
        }

        let allServers = (try? modelContext.fetch(FetchDescriptor<Server>())) ?? servers
        for server in servers {
            do {
                let credentials = try ServerCredentialBuilder.build(
                    for: server,
                    allServers: allServers,
                    modelContext: modelContext,
                    keyPrefix: "nx_health"
                )
                cleanupHandlers.append(credentials.cleanup)
                targets.append(HealthCheckService.Target(
                    id: server.id,
                    name: server.name,
                    connection: SSHConnectionTarget(host: server.host, port: server.port, username: server.username),
                    password: credentials.password,
                    privateKeyPath: credentials.privateKeyPath,
                    passphrase: credentials.passphrase,
                    knownFingerprints: knownFingerprints,
                    rules: rules(for: server.id),
                    jumps: credentials.jumps
                ))
            } catch {
                AppLogger.keychain.error("Health check credential preparation failed for \(server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                immediateResults.append(.unreachable(
                    id: server.id,
                    serverName: server.name,
                    message: String(localized: "Could not load stored credentials", comment: "Health check credential error")
                ))
            }
        }

        for result in immediateResults {
            results[result.id] = result
            completedCount += 1
        }

        // 分批推进以提供进度反馈，每批不超过固定并发上限
        let batchSize = HealthCheckService.maximumConcurrency
        var index = 0
        while index < targets.count {
            if Task.isCancelled { return }
            let end = min(index + batchSize, targets.count)
            let batch = Array(targets[index..<end])
            let batchResults = await HealthCheckService.run(targets: batch)
            guard !Task.isCancelled else { return }
            for result in batchResults {
                results[result.id] = result
                if let decision = result.pendingHostKey, pendingHostKey == nil {
                    pendingHostKey = decision
                    pendingServerID = result.id
                }
            }
            completedCount += batchResults.count
            index = end
        }

        NotificationCenter.default.post(name: .nexusShellHealthCheckDidFinish, object: nil)

        // 更新 Widget 只读摘要；未配置 App Group entitlement 时静默降级，不影响巡检本身
        try? WidgetSharedStore.publish(WidgetSummary.make(servers: allServers, results: results))

        // 仅对真实异常推送；待 TOFU 确认的连接不算健康故障。
        let actionable = results.values.filter { $0.requiresAttention && $0.pendingHostKey == nil }
        if !actionable.isEmpty {
            NotificationService.shared.notifyHealthAlert(
                failedCount: actionable.count,
                checkedCount: results.count
            )
        }
    }

    // MARK: - TOFU

    /// 用户确认信任后写入基线并重跑该台服务器。
    func trustHostKey(_ decision: HostKeyDecision, servers: [Server]) {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }
        do {
            let descriptor = FetchDescriptor<KnownHost>(predicate: #Predicate { $0.host == host && $0.port == port })
            if let existing = try modelContext.fetch(descriptor).first {
                existing.fingerprint = fingerprint
                existing.lastSeenAt = Date()
            } else {
                modelContext.insert(KnownHost(host: host, port: port, fingerprint: fingerprint))
            }
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to persist health check host key: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error")
            pendingHostKey = nil
            return
        }

        let targetID = pendingServerID
        pendingHostKey = nil
        pendingServerID = nil
        guard let targetID, let server = servers.first(where: { $0.id == targetID }) else { return }
        selectedServerIDs = [targetID]
        start(servers: [server])
    }

    func rejectHostKey() {
        pendingHostKey = nil
        pendingServerID = nil
    }

    /// 仅收起确认框（保留被阻断的服务器，便于用户再次点击运行）。
    func dismissPendingHostKey() {
        pendingHostKey = nil
    }
}
