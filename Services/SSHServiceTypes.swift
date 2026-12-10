import Foundation

// MARK: - 错误与状态

enum SSHError: LocalizedError, Equatable {
    case connectionFailed(String)
    case authenticationFailed(String)
    case commandFailed(String)
    case timeout
    case notConnected
    case invalidConfiguration
    /// Host Key 指纹待用户在 UI 确认（首次或变更），连接已按设计阻断
    case hostKeyPending

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason): return String(localized: "Connection failed: \(reason)", comment: "SSH connection error")
        case .authenticationFailed(let reason): return String(localized: "Authentication failed: \(reason)", comment: "SSH auth error")
        case .commandFailed(let reason): return String(localized: "Command failed: \(reason)", comment: "SSH command error")
        case .timeout: return String(localized: "Connection timed out", comment: "SSH timeout error")
        case .notConnected: return String(localized: "Not connected to server", comment: "SSH not connected error")
        case .invalidConfiguration: return String(localized: "Invalid server configuration", comment: "SSH config error")
        case .hostKeyPending: return String(localized: "Waiting for host key confirmation", comment: "SSH host key pending")
        }
    }
}

enum SessionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int, maxAttempts: Int)
    case error(String)

    var displayText: String {
        switch self {
        case .disconnected: return String(localized: "Disconnected", comment: "SSH session status")
        case .connecting: return String(localized: "Connecting...", comment: "SSH session status")
        case .connected: return String(localized: "Connected", comment: "SSH session status")
        case .reconnecting(let attempt, let max): return String(localized: "Reconnecting (\(attempt)/\(max))...", comment: "SSH reconnection status")
        case .error(let msg): return String(localized: "Error: \(msg)", comment: "SSH error status")
        }
    }
}

/// Host Key TOFU 决策（值类型，跨线程安全传递到主线程）。
enum HostKeyDecision: Sendable, Equatable {
    case newHost(host: String, port: Int, fingerprint: String)
    case changed(host: String, port: Int, previous: String, current: String)
}

/// 不含 SwiftData 对象的连接快照，可安全传入批量命令的并发任务。
struct SSHConnectionTarget: Sendable {
    let host: String
    let port: Int
    let username: String
}

/// 跳板机（ProxyJump）一跳的完整凭据快照。每一跳都必须完成各自的 TOFU 校验。
struct SSHJumpTarget: Sendable {
    let connection: SSHConnectionTarget
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
}

/// 一次连接所需的凭据快照，避免后台队列直接持有 SwiftData 对象。
/// 声明为 internal 以便 `SSHService+Connect.swift` 的扩展复用。
struct ConnectionParams: Sendable {
    let host: String
    let port: Int
    let username: String
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
    /// 跳板机链路，按「最外层 → 最靠近目标」排序；空数组表示直连。
    let jumps: [SSHJumpTarget]
}

// MARK: - PTY 就绪门闩

/// 用锁保护的就绪门闩，消除 startShell 里 continuation 的数据竞争与丢失唤醒。
final class PTYReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var isReady = false
    private var pendingError: Error?

    func wait() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let error = pendingError {
                lock.unlock()
                cont.resume(throwing: error)
                return
            }
            if isReady {
                lock.unlock()
                cont.resume()
                return
            }
            continuation = cont
            lock.unlock()
        }
    }

    func signalReady() {
        lock.lock()
        isReady = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func signalFailure(_ error: Error) {
        lock.lock()
        pendingError = error
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
