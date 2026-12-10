import Foundation
import NIOCore
import Citadel

/// 远程端口转发（`ssh -R`）：在服务器侧监听，把连接转发回本机目标服务。
///
/// 使用 Citadel 0.12.1 公开的 `runRemotePortForward(host:port:forwardingTo:port:onOpen:)`。
final class RemotePortForwardTunnel: @unchecked Sendable {
    private let session: PortForwardSession
    private var task: Task<Void, Never>?

    private init(session: PortForwardSession, task: Task<Void, Never>) {
        self.session = session
        self.task = task
    }

    static func start(
        rule: PortForwardRule.Snapshot,
        connection: SSHConnectionTarget,
        credentials: PortForwardCredentials,
        onFailure: @escaping @Sendable (String) -> Void
    ) async throws -> RemotePortForwardTunnel {
        let session = try await PortForwardConnection.open(connection: connection, credentials: credentials)
        let gate = ForwardReadyGate()
        let host = rule.bindHost
        let bindPort = rule.bindPort
        let targetHost = rule.targetHost
        let targetPort = rule.targetPort

        let task = Task {
            do {
                try await session.client.runRemotePortForward(
                    host: host,
                    port: bindPort,
                    forwardingTo: targetHost,
                    port: targetPort
                ) { _ in
                    gate.succeed()
                }
                // 正常返回意味着转发被服务器结束
                gate.fail(PortForwardError.connectionFailed(
                    String(localized: "Remote forward ended", comment: "Remote port forward ended")
                ))
            } catch {
                gate.fail(error)
                if !(error is CancellationError) {
                    onFailure(error.localizedDescription)
                }
            }
        }

        // 服务器拒绝监听或迟迟无响应时，避免无限等待
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            gate.fail(PortForwardError.connectionFailed(
                String(localized: "Timed out waiting for the remote server to accept the forward", comment: "Remote forward timeout")
            ))
        }

        do {
            try await gate.wait()
            AppLogger.network.info("Remote forward listening on \(host, privacy: .public):\(bindPort, privacy: .public)")
            return RemotePortForwardTunnel(session: session, task: task)
        } catch {
            task.cancel()
            await session.close()
            throw PortForwardError.bindFailed(error.localizedDescription)
        }
    }

    func stop() async {
        task?.cancel()
        task = nil
        await session.close()
    }
}
