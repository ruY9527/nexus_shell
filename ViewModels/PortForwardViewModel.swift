import Foundation
import SwiftData

/// 端口转发页面状态：规则 CRUD、隧道启停与错误反馈。
@MainActor
@Observable
final class PortForwardViewModel {
    var rules: [PortForwardRule] = []
    var errorMessage: String?
    private let modelContext: ModelContext
    private let service = PortForwardService.shared

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func loadRules(for serverID: UUID?) {
        do {
            let descriptor = FetchDescriptor<PortForwardRule>(sortBy: [SortDescriptor(\.createdAt)])
            let all = try modelContext.fetch(descriptor)
            rules = serverID.map { id in all.filter { $0.serverId == id } } ?? all
        } catch {
            AppLogger.database.error("Failed to fetch port forward rules: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to load port forwarding rules", comment: "Port forward load error")
        }
    }

    func status(for rule: PortForwardRule) -> PortForwardStatus {
        service.status(for: rule.id)
    }

    func toggle(rule: PortForwardRule, allServers: [Server]) async {
        if service.status(for: rule.id).isBusy {
            await stop(rule: rule)
        } else {
            await start(rule: rule, allServers: allServers)
        }
    }

    func start(rule: PortForwardRule, allServers: [Server]) async {
        guard let server = allServers.first(where: { $0.id == rule.serverId }) else {
            errorMessage = String(localized: "The server for this rule no longer exists", comment: "Port forward missing server")
            return
        }
        if let message = rule.validationError() {
            errorMessage = message
            return
        }

        var cleanup: (() -> Void)?
        defer { cleanup?() }
        do {
            let credentials = try ServerCredentialBuilder.build(
                for: server,
                allServers: allServers,
                modelContext: modelContext,
                keyPrefix: "nx_tunnel"
            )
            cleanup = credentials.cleanup
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
            let fingerprints = Dictionary(
                knownHosts.map { ("\($0.host):\($0.port)", $0.fingerprint) },
                uniquingKeysWith: { first, _ in first }
            )
            let tunnelCredentials = PortForwardCredentials(
                password: credentials.password,
                privateKeyPath: credentials.privateKeyPath,
                passphrase: credentials.passphrase,
                knownFingerprints: fingerprints,
                jumps: credentials.jumps
            )
            await service.start(
                rule: rule.snapshot,
                connection: SSHConnectionTarget(host: server.host, port: server.port, username: server.username),
                credentials: tunnelCredentials
            )
            if case .failed(let message) = service.status(for: rule.id) {
                errorMessage = message
            }
        } catch {
            AppLogger.keychain.error("Port forward credential preparation failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Could not load stored credentials", comment: "Health check credential error")
        }
    }

    func stop(rule: PortForwardRule) async {
        await service.stop(ruleID: rule.id)
    }

    func stopAll(for server: Server) async {
        let snapshots = rules.filter { $0.serverId == server.id }.map(\.snapshot)
        await service.stopAll(for: server.id, rules: snapshots)
    }

    /// 建立会话时按规则自动启动（`autoStart == true`）。
    func startAutoRules(for server: Server, allServers: [Server]) async {
        for rule in rules where rule.autoStart && rule.serverId == server.id {
            if service.status(for: rule.id).isBusy { continue }
            await start(rule: rule, allServers: allServers)
        }
    }

    func addRule(serverID: UUID) -> PortForwardRule {
        let rule = PortForwardRule(serverId: serverID)
        modelContext.insert(rule)
        persist()
        loadRules(for: serverID)
        return rule
    }

    func delete(_ rule: PortForwardRule) {
        Task { await service.stop(ruleID: rule.id) }
        modelContext.delete(rule)
        rules.removeAll { $0.id == rule.id }
        persist()
    }

    func persist() {
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to save port forward rule: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to save port forwarding rule", comment: "Port forward save error")
        }
    }
}
