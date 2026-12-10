import SwiftUI

/// 终端会话 Tab 栏：会话切换、新建会话菜单与关闭确认。
///
/// 从 `TerminalWorkspaceView` 拆出（单文件行数上限），逻辑保持与拆分前一致。
@MainActor
struct TerminalSessionTabBar: View {
    let sessionManager: TerminalSessionManager
    let servers: [Server]
    let onCreateSession: (Server) -> Void

    @State private var showCloseConfirmation: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(orderedSessions, id: \.id) { entry in
                    sessionTab(id: entry.id, viewModel: entry.viewModel)
                }
                newSessionMenu
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(height: 52)
        .background(.bar)
    }

    /// 有序的 (id, viewModel) 对，过滤掉异常缺失的会话
    private var orderedSessions: [(id: UUID, viewModel: TerminalViewModel)] {
        sessionManager.orderedIDs.compactMap { id in
            guard let viewModel = sessionManager.sessions[id] else { return nil }
            return (id, viewModel)
        }
    }

    @ViewBuilder
    private func sessionTab(id: UUID, viewModel: TerminalViewModel) -> some View {
        let isCurrent = id == sessionManager.currentSessionID || id == sessionManager.secondarySessionID
        let isSecondary = id == sessionManager.secondarySessionID
        HStack(spacing: 6) {
            Circle()
                .fill(viewModel.isConnected ? Color.green : (viewModel.isConnecting ? Color.orange : Color.gray))
                .frame(width: 6, height: 6)
            if isSecondary {
                Image(systemName: "rectangle.split.2x1.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("In split pane"))
            }
            Text(tabTitle(for: viewModel))
                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                .lineLimit(1)
            Button {
                showCloseConfirmation = id
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close session"))
            .confirmationDialog(
                Text("Close session?"),
                isPresented: Binding(
                    get: { showCloseConfirmation == id },
                    set: { if !$0 { showCloseConfirmation = nil } }
                )
            ) {
                Button("Close", role: .destructive) {
                    sessionManager.closeSession(id: id)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(isCurrent ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            sessionManager.select(id: id)
        }
    }

    private var newSessionMenu: some View {
        Menu {
            if let current = sessionManager.currentSession {
                Button {
                    onCreateSession(current.server)
                } label: {
                    Label("New session for current server", systemImage: "plus.rectangle.on.rectangle")
                }
                Divider()
            }
            ForEach(servers) { server in
                Button {
                    onCreateSession(server)
                } label: {
                    Label(server.name, systemImage: "server.rack")
                }
                .accessibilityLabel("New session for \(server.name)")
            }
        } label: {
            Image(systemName: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityLabel("New Session")
        .accessibilityHint("Create another terminal session")
    }

    private func tabTitle(for session: TerminalViewModel) -> String {
        let sameServerSessions = sessionManager.orderedSessions.filter { $0.server.id == session.server.id }
        guard sameServerSessions.count > 1,
              let index = sameServerSessions.firstIndex(where: { $0.sessionID == session.sessionID }) else {
            return session.server.name
        }
        return "\(session.server.name) #\(index + 1)"
    }
}
