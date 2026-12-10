import Foundation
import NIOCore

/// 双向字节中继：本地 socket ↔ SSH `direct-tcpip` 通道。
///
/// 两侧通道的出站类型都是 `ByteBuffer`（SSH 侧由 Citadel 的 `DataToBufferCodec` 转换），
/// 因此可以直接互相 `write`/`flush`，无需额外编解码。
final class TCPRelayHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let lock = NSLock()
    private var peer: Channel?
    private var pending: [ByteBuffer] = []
    private var didClose = false
    private let onClose: (@Sendable () -> Void)?

    init(onClose: (@Sendable () -> Void)? = nil) {
        self.onClose = onClose
    }

    /// 对端通道就绪后补发此前缓冲的数据（SSH 通道建立前本地可能已读入首包）。
    func setPeer(_ channel: Channel) {
        lock.lock()
        peer = channel
        let buffered = pending
        pending = []
        lock.unlock()

        for buffer in buffered {
            channel.write(NIOAny(buffer), promise: nil)
            channel.flush()
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        lock.lock()
        let current = peer
        if current == nil {
            pending.append(buffer)
            lock.unlock()
            return
        }
        lock.unlock()

        current.write(NIOAny(buffer), promise: nil)
        current.flush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        closePeer()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        AppLogger.network.error("Tunnel relay error: \(error.localizedDescription, privacy: .public)")
        closePeer()
        context.close(promise: nil)
    }

    private func closePeer() {
        lock.lock()
        let current = peer
        peer = nil
        let alreadyClosed = didClose
        didClose = true
        pending = []
        lock.unlock()

        guard !alreadyClosed else { return }
        current?.close(promise: nil)
        onClose?()
    }
}

/// 线程安全的活跃连接计数，变化时回调到主线程用于状态展示。
final class ConnectionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private let onChange: @Sendable (Int) -> Void

    init(onChange: @escaping @Sendable (Int) -> Void) {
        self.onChange = onChange
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() {
        lock.lock()
        value += 1
        let current = value
        lock.unlock()
        onChange(current)
    }

    func decrement() {
        lock.lock()
        value = max(value - 1, 0)
        let current = value
        lock.unlock()
        onChange(current)
    }
}

/// 一次性就绪门闩（远程转发需等待服务器确认监听成功）。
final class ForwardReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var resolved: Result<Void, Error>?

    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let resolved {
                lock.unlock()
                continuation.resume(with: resolved)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func succeed() {
        resolve(.success(()))
    }

    func fail(_ error: Error) {
        resolve(.failure(error))
    }

    private func resolve(_ result: Result<Void, Error>) {
        lock.lock()
        guard resolved == nil else { lock.unlock(); return }
        resolved = result
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
