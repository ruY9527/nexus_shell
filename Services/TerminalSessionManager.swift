import SwiftUI
import SwiftData

/// App 级全局多会话管理器：持有所有活跃 SSH 会话，切换 Tab 不断连。
///
/// 使用约定：本类只从 SwiftUI View / @MainActor Task 中访问（均在实体主线程），
/// 因此所有状态变更天然发生在主线程，符合「禁止后台线程改 @Observable」的约束。
/// 未标注 @MainActor 是为了能在 ContentView 的 @State 初始化器中直接构造并注入环境。
@Observable
final class TerminalSessionManager {
    /// 以服务器 id 为键的活跃会话。会话在首次连接后一直保留，直到用户显式关闭或删除服务器。
    private(set) var sessions: [UUID: TerminalViewModel] = [:]
    /// 会话创建顺序，供 Tab 栏稳定排序。
    private(set) var orderedIDs: [UUID] = []
    private(set) var currentSessionID: UUID?

    /// 取（或创建）某服务器的会话；已存在则直接复用，绝不重建导致断连。
    @discardableResult
    @MainActor
    func session(for server: Server) -> TerminalViewModel {
        currentSessionID = server.id
        if let existing = sessions[server.id] { return existing }
        let viewModel = TerminalViewModel(server: server)
        sessions[server.id] = viewModel
        orderedIDs.append(server.id)
        return viewModel
    }

    /// 注入 ModelContext 到尚未配置的会话（SwiftUI @State 初始化拿不到 Environment）。
    @MainActor
    func configureSessions(with modelContext: ModelContext) {
        for viewModel in sessions.values {
            viewModel.configure(modelContext: modelContext)
        }
    }

    @MainActor
    func select(_ id: UUID) {
        guard sessions[id] != nil else { return }
        currentSessionID = id
    }

    var currentSession: TerminalViewModel? {
        guard let id = currentSessionID else { return nil }
        return sessions[id]
    }

    /// 关闭并移除一个会话（主动断开 SSH）。
    @MainActor
    func closeSession(id: UUID) {
        sessions[id]?.disconnect()
        sessions.removeValue(forKey: id)
        orderedIDs.removeAll { $0 == id }
        if currentSessionID == id {
            currentSessionID = orderedIDs.last
        }
    }

    /// 服务器被删除时调用：断开会话并移除，避免孤儿连接。
    @MainActor
    func handleServerDeleted(id: UUID) {
        closeSession(id: id)
    }

    var hasActiveSessions: Bool { !sessions.isEmpty }
}

// MARK: - 环境注入

private struct TerminalSessionManagerKey: EnvironmentKey {
    static let defaultValue = TerminalSessionManager()
}

extension EnvironmentValues {
    var terminalSessionManager: TerminalSessionManager {
        get { self[TerminalSessionManagerKey.self] }
        set { self[TerminalSessionManagerKey.self] = newValue }
    }
}
