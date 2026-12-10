import Foundation

/// 端口转发隧道管理器：负责启停、状态与服务器删除时的级联关闭。
///
/// 只处理「已解析好的「连接 + 凭据」」；SwiftData/Keychain 的组装在
/// `PortForwardViewModel` 中完成，避免服务层依赖数据模型。
@MainActor
@Observable
final class PortForwardService {
    static let shared = PortForwardService()

    private(set) var statuses: [UUID: PortForwardStatus] = [:]
    private var localTunnels: [UUID: LocalPortForwardTunnel] = [:]
    private var remoteTunnels: [UUID: RemotePortForwardTunnel] = [:]

    private init() {}

    func status(for ruleID: UUID) -> PortForwardStatus {
        statuses[ruleID] ?? .stopped
    }

    func activeRuleIDs() -> [UUID] {
        statuses.filter { $0.value.isRunning }.map(\.key)
    }

    /// 启动一条隧道。重复启动会先关闭旧隧道，保证同一规则只有一条活跃链路。
    func start(
        rule: PortForwardRule.Snapshot,
        connection: SSHConnectionTarget,
        credentials: PortForwardCredentials
    ) async {
        if let message = validationMessage(for: rule) {
            statuses[rule.id] = .failed(message)
            return
        }
        await stop(ruleID: rule.id)
        statuses[rule.id] = .starting

        switch rule.direction {
        case .local:
            do {
                let tunnel = try await LocalPortForwardTunnel.start(
                    rule: rule,
                    connection: connection,
                    credentials: credentials,
                    onConnectionsChanged: { [weak self] count in
                        Task { @MainActor in
                            guard let self else { return }
                            if case .failed = self.status(for: rule.id) { return }
                            self.statuses[rule.id] = .running(connections: count)
                        }
                    }
                )
                localTunnels[rule.id] = tunnel
                statuses[rule.id] = .running(connections: 0)
                AppLogger.network.info("Local forward started for rule \(rule.id.uuidString, privacy: .public)")
            } catch {
                AppLogger.network.error("Local forward failed: \(error.localizedDescription, privacy: .public)")
                statuses[rule.id] = .failed(error.localizedDescription)
            }
        case .remote:
            do {
                let tunnel = try await RemotePortForwardTunnel.start(
                    rule: rule,
                    connection: connection,
                    credentials: credentials,
                    onFailure: { [weak self] message in
                        Task { @MainActor in
                            self?.statuses[rule.id] = .failed(message)
                        }
                    }
                )
                remoteTunnels[rule.id] = tunnel
                statuses[rule.id] = .running(connections: 0)
                AppLogger.network.info("Remote forward started for rule \(rule.id.uuidString, privacy: .public)")
            } catch {
                AppLogger.network.error("Remote forward failed: \(error.localizedDescription, privacy: .public)")
                statuses[rule.id] = .failed(error.localizedDescription)
            }
        }
    }

    func stop(ruleID: UUID) async {
        if let tunnel = localTunnels.removeValue(forKey: ruleID) {
            await tunnel.stop()
        }
        if let tunnel = remoteTunnels.removeValue(forKey: ruleID) {
            await tunnel.stop()
        }
        statuses[ruleID] = .stopped
    }

    /// 删除服务器时级联关闭其名下所有隧道。
    func stopAll(for serverID: UUID, rules: [PortForwardRule.Snapshot]) async {
        for rule in rules where rule.serverId == serverID {
            await stop(ruleID: rule.id)
        }
    }

    /// App 进入后台或锁屏时可统一收口，避免遗留监听端口。
    func stopAllTunnels() async {
        let ids = Array(Set(localTunnels.keys).union(remoteTunnels.keys))
        for id in ids {
            await stop(ruleID: id)
        }
    }

    private func validationMessage(for rule: PortForwardRule.Snapshot) -> String? {
        if !(1...65535).contains(rule.bindPort) || !(1...65535).contains(rule.targetPort) {
            return String(localized: "Port must be between 1 and 65535", comment: "Port forward validation")
        }
        if rule.targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Target host is required", comment: "Port forward validation")
        }
        return nil
    }
}
