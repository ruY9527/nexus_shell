import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Citadel

/// 本地端口转发（`ssh -L`）：在本机 127.0.0.1 监听，把每条连接经 `direct-tcpip` 送到服务器侧目标。
///
/// Citadel 0.12.1 已公开 `createDirectTCPIPChannel(using:initialize:)`，因此无需自造通道协议。
final class LocalPortForwardTunnel: @unchecked Sendable {
    private let session: PortForwardSession
    private let group: MultiThreadedEventLoopGroup
    private let serverChannel: Channel

    private init(session: PortForwardSession, group: MultiThreadedEventLoopGroup, serverChannel: Channel) {
        self.session = session
        self.group = group
        self.serverChannel = serverChannel
    }

    static func start(
        rule: PortForwardRule.Snapshot,
        connection: SSHConnectionTarget,
        credentials: PortForwardCredentials,
        onConnectionsChanged: @escaping @Sendable (Int) -> Void
    ) async throws -> LocalPortForwardTunnel {
        let session = try await PortForwardConnection.open(connection: connection, credentials: credentials)
        do {
            let originator = try SocketAddress(ipAddress: "127.0.0.1", port: rule.bindPort)
            let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            let counter = ConnectionCounter(onChange: onConnectionsChanged)

            let bootstrap = ServerBootstrap(group: group)
                .serverChannelOption(ChannelOptions.backlog, value: 16)
                .childChannelInitializer { child in
                    counter.increment()
                    let relay = TCPRelayHandler { counter.decrement() }
                    return child.pipeline.addHandler(relay).flatMap {
                        // SSH 通道的建立是异步的：先挂中继处理器缓冲首包，再补挂对端。
                        Task {
                            do {
                                let sshChannel = try await session.client.createDirectTCPIPChannel(
                                    using: SSHChannelType.DirectTCPIP(
                                        targetHost: rule.targetHost,
                                        targetPort: rule.targetPort,
                                        originatorAddress: originator
                                    ),
                                    initialize: { $0.eventLoop.makeSucceededVoidFuture() }
                                )
                                let peerRelay = TCPRelayHandler { child.close(promise: nil) }
                                try await sshChannel.pipeline.addHandler(peerRelay).get()
                                relay.setPeer(sshChannel)
                                peerRelay.setPeer(child)
                            } catch {
                                AppLogger.network.error("direct-tcpip creation failed: \(error.localizedDescription, privacy: .public)")
                                counter.decrement()
                                child.close(promise: nil)
                            }
                        }
                        return child.eventLoop.makeSucceededVoidFuture()
                    }
                }

            let serverChannel = try await bootstrap.bind(host: "127.0.0.1", port: rule.bindPort).get()
            AppLogger.network.info("Local forward listening on 127.0.0.1:\(rule.bindPort, privacy: .public)")
            return LocalPortForwardTunnel(session: session, group: group, serverChannel: serverChannel)
        } catch {
            await session.close()
            throw PortForwardError.bindFailed(error.localizedDescription)
        }
    }

    func stop() async {
        let closeFuture = serverChannel.close()
        _ = try? await closeFuture.get()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.shutdownGracefully { _ in continuation.resume() }
        }
        await session.close()
    }
}
