import Foundation
import SwiftData

// MARK: - 会话建立后自动拉起端口转发隧道

@MainActor
extension TerminalViewModel {

    /// 连接成功后，按 `PortForwardRule.autoStart` 拉起该服务器的隧道。
    ///
    /// 复用会话已经装配好的凭据（含跳板机链路与临时私钥路径），避免二次读取 Keychain
    /// 或重复生成私钥临时文件；临时文件的清理仍由 `performConnection` 的 defer 负责，
    /// 而隧道在连接建立时即完成认证，之后不再访问该路径。
    ///
    /// 失败不阻断会话：隧道错误只写入日志与 `PortForwardService.statuses`，由端口转发页展示。
    func startAutoTunnels(for server: Server, credentials: ServerCredentials) async {
        guard let modelContext else { return }
        let serverID = server.id
        do {
            let descriptor = FetchDescriptor<PortForwardRule>(
                predicate: #Predicate<PortForwardRule> { $0.serverId == serverID },
                sortBy: [SortDescriptor(\.createdAt)]
            )
            let pending = try modelContext.fetch(descriptor).filter { $0.autoStart }
            guard !pending.isEmpty else { return }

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
            let connection = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)

            for rule in pending {
                // 已由用户手动启动的隧道不重复拉起
                if PortForwardService.shared.status(for: rule.id).isBusy { continue }
                await PortForwardService.shared.start(
                    rule: rule.snapshot,
                    connection: connection,
                    credentials: tunnelCredentials
                )
            }
        } catch {
            AppLogger.network.error("Auto-start tunnels failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
