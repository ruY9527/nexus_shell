import SwiftUI
import SwiftData

/// 终端会话统一管理器。会话使用独立 sessionID，允许同一服务器同时存在多个会话。
@Observable
final class TerminalSessionManager {
    private(set) var sessions: [UUID: TerminalViewModel] = [:]
    private(set) var orderedIDs: [UUID] = []
    private(set) var currentSessionID: UUID?

    var currentSession: TerminalViewModel? {
        guard let currentSessionID else { return nil }
        return sessions[currentSessionID]
    }

    var orderedSessions: [TerminalViewModel] {
        orderedIDs.compactMap { sessions[$0] }
    }

    var hasActiveSessions: Bool { !orderedIDs.isEmpty }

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

    @MainActor
    func select(_ session: TerminalViewModel) {
        select(id: session.sessionID)
    }

    @MainActor
    func select(id: UUID) {
        guard sessions[id] != nil else { return }
        currentSessionID = id
    }

    @MainActor
    func closeSession(id: UUID) {
        guard sessions[id] != nil else { return }
        sessions.removeValue(forKey: id)?.disconnect()
        orderedIDs.removeAll { $0 == id }
        guard currentSessionID == id else { return }

        currentSessionID = orderedIDs.last
    }

    @MainActor
    func handleServerDeleted(id: UUID) {
        let affectedIDs = orderedIDs.filter { sessions[$0]?.server.id == id }
        affectedIDs.forEach { closeSession(id: $0) }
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
