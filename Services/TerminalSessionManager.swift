import SwiftUI
import SwiftData

/// 终端会话统一管理器。会话使用独立 sessionID，允许同一服务器同时存在多个会话。
///
/// iPad 分屏（3.1）：`secondarySessionID` 记录副窗格会话，`focusedPane` 记录焦点窗格。
/// 工具栏、键盘输入与快捷键一律路由到焦点窗格；关闭副窗格会话自动回退单窗格。
@Observable
final class TerminalSessionManager {
    /// 分屏焦点窗格。未开启分屏时恒为 `.primary`。
    enum Pane: String, Equatable, Sendable {
        case primary
        case secondary
    }

    private(set) var sessions: [UUID: TerminalViewModel] = [:]
    private(set) var orderedIDs: [UUID] = []
    private(set) var currentSessionID: UUID?
    /// 副窗格会话（nil 表示未分屏）
    private(set) var secondarySessionID: UUID?
    private(set) var focusedPane: Pane = .primary

    var currentSession: TerminalViewModel? {
        guard let currentSessionID else { return nil }
        return sessions[currentSessionID]
    }

    var secondarySession: TerminalViewModel? {
        guard let secondarySessionID else { return nil }
        return sessions[secondarySessionID]
    }

    var orderedSessions: [TerminalViewModel] {
        orderedIDs.compactMap { sessions[$0] }
    }

    var hasActiveSessions: Bool { !orderedIDs.isEmpty }
    var isSplitEnabled: Bool { secondarySessionID != nil }

    /// 键盘输入与工具栏操作的落点。
    var focusedSession: TerminalViewModel? {
        if focusedPane == .secondary, let secondary = secondarySession { return secondary }
        return currentSession
    }

    /// 打开服务器时聚焦其最近会话；没有会话时才创建。
    @MainActor
    func session(for server: Server) -> TerminalViewModel {
        if let existing = orderedIDs.lazy.compactMap({ self.sessions[$0] }).last(where: { $0.server.id == server.id }) {
            currentSessionID = existing.sessionID
            return existing
        }
        return createNewSession(for: server)
    }

    /// 始终创建新会话，即使该服务器已有打开的标签页。
    @MainActor
    @discardableResult
    func createNewSession(for server: Server) -> TerminalViewModel {
        let session = TerminalViewModel(server: server)
        sessions[session.sessionID] = session
        orderedIDs.append(session.sessionID)
        currentSessionID = session.sessionID
        return session
    }

    @MainActor
    func configureSessions(with context: ModelContext) {
        for session in sessions.values {
            session.configure(modelContext: context)
        }
    }

    // MARK: - 会话切换

    /// 选中会话。分屏时按焦点窗格落位：焦点在副窗格则替换副窗格。
    @MainActor
    func select(_ session: TerminalViewModel) {
        select(id: session.sessionID)
    }

    @MainActor
    func select(id: UUID) {
        guard sessions[id] != nil else { return }
        if isSplitEnabled {
            if id == secondarySessionID {
                focusedPane = .secondary
                return
            }
            if focusedPane == .secondary, id != currentSessionID {
                secondarySessionID = id
                return
            }
        }
        currentSessionID = id
        focusedPane = .primary
    }

    @MainActor
    func closeSession(id: UUID) {
        guard sessions[id] != nil else { return }
        let wasSecondary = secondarySessionID == id
        sessions.removeValue(forKey: id)?.disconnect()
        orderedIDs.removeAll { $0 == id }

        // 关闭副窗格会话：自动回退单窗格，焦点交还主窗格
        if wasSecondary {
            secondarySessionID = nil
            focusedPane = .primary
        }

        guard currentSessionID == id else { return }
        currentSessionID = orderedIDs.last
        if orderedIDs.isEmpty {
            // 主窗格也没了：清空分屏状态，避免残留悬空焦点
            secondarySessionID = nil
            focusedPane = .primary
        } else if focusedPane == .secondary, secondarySessionID == nil {
            focusedPane = .primary
        }
    }

    @MainActor
    func handleServerDeleted(id: UUID) {
        let affectedIDs = orderedIDs.filter { sessions[$0]?.server.id == id }
        affectedIDs.forEach { closeSession(id: $0) }
    }

    // MARK: - 分屏

    /// 把已存在的会话放进副窗格。
    @MainActor
    func openSplit(with sessionID: UUID) {
        guard sessions[sessionID] != nil, sessionID != currentSessionID else { return }
        secondarySessionID = sessionID
        focusedPane = .secondary
    }

    /// 为服务器新开一个会话并放入副窗格（主窗格保持不变）。
    @MainActor
    @discardableResult
    func openSplit(for server: Server) -> TerminalViewModel {
        let previousPrimary = currentSessionID
        let session = createNewSession(for: server)
        guard let previousPrimary, sessions[previousPrimary] != nil else {
            // 之前没有任何会话：新会话直接当主窗格，不进分屏
            secondarySessionID = nil
            focusedPane = .primary
            return session
        }
        currentSessionID = previousPrimary
        secondarySessionID = session.sessionID
        focusedPane = .secondary
        return session
    }

    /// 关闭分屏：仅解除副窗格绑定，会话本身保留在标签栏中。
    @MainActor
    func closeSplit() {
        secondarySessionID = nil
        focusedPane = .primary
    }

    @MainActor
    func focus(_ pane: Pane) {
        guard pane == .primary || isSplitEnabled else { return }
        focusedPane = pane
    }

    @MainActor
    func toggleFocus() {
        guard isSplitEnabled else { return }
        focusedPane = focusedPane == .primary ? .secondary : .primary
    }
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
