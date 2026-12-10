import Foundation

/// 通用超时包装：`operation` 未在 `interval` 内完成即抛出 `AsyncTimeoutError`。
///
/// 注意：这里只取消 TaskGroup 内的子任务，被包装的操作本身若忽略取消，
/// 仍可能在后台继续跑完——调用方不得依赖「超时即彻底停止」的语义。
func withTimeout<T: Sendable>(
    _ interval: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            throw AsyncTimeoutError()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

struct AsyncTimeoutError: Error {}
