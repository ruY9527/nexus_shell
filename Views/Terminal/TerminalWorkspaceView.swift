import SwiftUI
import SwiftData

/// Terminal Tab 的工作区外壳：多会话 Tab 栏 + 当前会话终端 + 无会话时的快速启动台。
/// 会话由 App 级 TerminalSessionManager 持有，切换 Tab / 切会话都不重建、不断连。
struct TerminalWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var servers: [Server]
    let sessionManager: TerminalSessionManager
    /// 快速启动台“去服务器列表”入口；由 ContentView 注入以切换 Tab。
    var onGoToServers: (() -> Void)?

    @State private var showCloseConfirmation: UUID?

    private var recentServers: [Server] {
        servers.sorted { lhs, rhs in
            switch (lhs.lastConnected, rhs.lastConnected) {
            case let (l?, r?): return l > r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return lhs.name < rhs.name
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if sessionManager.hasActiveSessions, let current = sessionManager.currentSession {
                    sessionWorkspace(current: current)
                } else {
                    quickLauncher
                }
            }
            .navigationTitle("Terminal")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - 多会话工作区

    @ViewBuilder
    private func sessionWorkspace(current: TerminalViewModel) -> some View {
        VStack(spacing: 0) {
            sessionTabBar
            Divider()
            TerminalView(server: current.server, viewModel: current)
                .id(current.server.id) // 切换会话时重建视图树，但共享同一个 ViewModel（连接保留）
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 有序的 (id, viewModel) 对，供 Tab 栏稳定渲染（过滤掉异常缺失的会话）
    private var orderedSessions: [(id: UUID, viewModel: TerminalViewModel)] {
        sessionManager.orderedIDs.compactMap { id in
            guard let vm = sessionManager.sessions[id] else { return nil }
            return (id, vm)
        }
    }

    private var sessionTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(orderedSessions, id: \.id) { entry in
                    sessionTab(id: entry.id, viewModel: entry.viewModel)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(height: 52)
        .background(.bar)
    }

    @ViewBuilder
    private func sessionTab(id: UUID, viewModel: TerminalViewModel) -> some View {
        let isCurrent = id == sessionManager.currentSessionID
        HStack(spacing: 6) {
            Circle()
                .fill(viewModel.isConnected ? Color.green : (viewModel.isConnecting ? Color.orange : Color.gray))
                .frame(width: 6, height: 6)
            Text(viewModel.server.name)
                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                .lineLimit(1)
            Button {
                showCloseConfirmation = id
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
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
            sessionManager.select(id)
        }
    }

    // MARK: - 快速启动台

    private var quickLauncher: some View {
        Group {
            if recentServers.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "No Active Sessions", comment: "Empty terminal launcher title"),
                          systemImage: "terminal")
                } description: {
                    Text(String(localized: "Add a server to start an SSH session, or pick a recent connection below.",
                                comment: "Empty terminal launcher description"))
                } actions: {
                    if let onGoToServers {
                        Button(String(localized: "Go to Servers", comment: "Go to servers tab")) {
                            onGoToServers()
                        }
                    }
                }
            } else {
                List {
                    Section(String(localized: "Recent Connections", comment: "Recent servers section")) {
                        ForEach(recentServers.prefix(8)) { server in
                            Button {
                                _ = sessionManager.session(for: server)
                                sessionManager.configureSessions(with: modelContext)
                            } label: {
                                HStack(spacing: 12) {
                                    RoundedRectangle(cornerRadius: 9)
                                        .fill(Color(hex: server.color))
                                        .frame(width: 38, height: 38)
                                        .overlay {
                                            Image(systemName: "server.rack").foregroundStyle(.white)
                                        }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(server.name).font(.headline)
                                        Text(server.displayAddress)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle.fill").foregroundStyle(.blue)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let onGoToServers {
                        Section {
                            Button(String(localized: "Go to Servers", comment: "Go to servers tab"), action: onGoToServers)
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    TerminalWorkspaceView(sessionManager: TerminalSessionManager())
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self])
}
