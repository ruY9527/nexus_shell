import SwiftUI
import SwiftData

/// Terminal Tab 的工作区外壳：多会话 Tab 栏 + 单窗格或 iPad 分屏 + 硬件键盘快捷键。
/// 会话由 App 级 TerminalSessionManager 持有，切换 Tab / 切会话都不重建、不断连。
@MainActor
struct TerminalWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query private var servers: [Server]
    let sessionManager: TerminalSessionManager
    /// 快速启动台“去服务器列表”入口；由 ContentView 注入以切换 Tab。
    var onGoToServers: (() -> Void)?
    /// 立即锁屏入口；由 ContentView 注入（仅在开启生物识别锁时生效）。
    var onLock: (() -> Void)?

    @State private var splitMode: TerminalSplitMode = .terminals
    @State private var showCheatSheet = false
    @State private var showLockUnavailableHint = false

    private var isRegularWidth: Bool { horizontalSizeClass == .regular }
    private var focusedSession: TerminalViewModel? { sessionManager.focusedSession }
    private var biometricLockEnabled: Bool {
        UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled)
    }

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
            .toolbar { workspaceToolbar }
            .sheet(isPresented: $showCheatSheet) {
                ShortcutCheatSheet()
                    .presentationDetents([.medium, .large])
            }
            .alert("Biometric lock is off", isPresented: $showLockUnavailableHint) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Enable app lock in Settings to use ⌘L.")
            }
            .background { shortcutLayer }
        }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isRegularWidth, sessionManager.hasActiveSessions {
                splitMenu
            }
            Button {
                showCheatSheet = true
            } label: {
                Image(systemName: "keyboard")
            }
            .accessibilityLabel(Text("Keyboard Shortcuts"))
        }
    }

    /// 分屏入口：仅 iPad（regular width）显示，未分屏时提供两种开启方式。
    private var splitMenu: some View {
        Menu {
            if sessionManager.isSplitEnabled {
                Picker(selection: $splitMode) {
                    ForEach(TerminalSplitMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                } label: {
                    Text("Right Pane")
                }
                Button {
                    sessionManager.toggleFocus()
                } label: {
                    Label("Toggle Pane Focus", systemImage: "rectangle.split.2x1")
                }
                Divider()
                Button(role: .destructive) {
                    sessionManager.closeSplit()
                } label: {
                    Label("Close Split", systemImage: "rectangle")
                }
            } else {
                Button {
                    openSplitWithNewSession()
                } label: {
                    Label("Split with a New Session", systemImage: "rectangle.split.2x1")
                }
                if let other = anotherSessionForSplit {
                    Button {
                        sessionManager.openSplit(with: other.sessionID)
                    } label: {
                        Label("Split with Another Session", systemImage: "rectangle.split.2x1.fill")
                    }
                }
            }
        } label: {
            Image(systemName: sessionManager.isSplitEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
        }
        .accessibilityLabel(Text("Split Pane"))
    }

    private var anotherSessionForSplit: TerminalViewModel? {
        sessionManager.orderedSessions.first { $0.sessionID != sessionManager.currentSessionID }
    }

    // MARK: - 多会话工作区

    @ViewBuilder
    private func sessionWorkspace(current: TerminalViewModel) -> some View {
        VStack(spacing: 0) {
            TerminalSessionTabBar(
                sessionManager: sessionManager,
                servers: servers,
                onCreateSession: { createSession(for: $0) }
            )
            Divider()

            if isRegularWidth,
               let secondary = sessionManager.secondarySession,
               secondary.sessionID != current.sessionID {
                TerminalSplitWorkspace(
                    sessionManager: sessionManager,
                    primary: current,
                    secondary: secondary,
                    mode: $splitMode
                )
            } else {
                TerminalView(server: current.server, viewModel: current)
                    .id(current.sessionID) // 每个会话独立视图身份，ViewModel 与连接由管理器保留
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func createSession(for server: Server) {
        let session = sessionManager.createNewSession(for: server)
        session.configure(modelContext: modelContext)
    }

    private func openSplitWithNewSession() {
        let server = sessionManager.currentSession?.server ?? servers.first
        guard let server else { return }
        let session = sessionManager.openSplit(for: server)
        session.configure(modelContext: modelContext)
    }

    // MARK: - 快捷键

    private var shortcutLayer: some View {
        TerminalShortcutCommands(
            onCreateSession: {
                guard let server = sessionManager.currentSession?.server else { return }
                createSession(for: server)
            },
            onCloseSession: {
                guard let focusedSession else { return }
                sessionManager.closeSession(id: focusedSession.sessionID)
            },
            onSelectIndex: { index in
                let ids = sessionManager.orderedIDs
                guard index >= 1, index <= ids.count else { return }
                sessionManager.select(id: ids[index - 1])
            },
            onToggleSearch: {
                guard let focusedSession else { return }
                focusedSession.showSearchBar.toggle()
                if !focusedSession.showSearchBar { focusedSession.closeSearch() }
            },
            onClearScreen: {
                guard let focusedSession else { return }
                focusedSession.buffer.clear()
                HapticManager.impact(.light)
            },
            onAdjustFont: { direction in
                _ = TerminalFontSwitcher.adjust(direction)
            },
            onLock: {
                guard biometricLockEnabled, let onLock else {
                    showLockUnavailableHint = true
                    return
                }
                HapticManager.impact(.medium)
                onLock()
            },
            canLock: biometricLockEnabled && onLock != nil,
            onToggleFocus: { sessionManager.toggleFocus() }
        )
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
    TerminalWorkspaceView(sessionManager: TerminalSessionManager(), onGoToServers: nil, onLock: nil)
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, SSHKey.self, HealthCheckRule.self, PortForwardRule.self])
}
