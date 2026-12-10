import SwiftUI
import SwiftData

@MainActor
struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: Tab = .servers
    @State private var selectedRootSection: Tab? = .servers
    // 冷启动即按锁屏配置决定初始状态：
    // 未开启锁屏 → 直接进主界面（不再闪现锁屏页）；已开启 → 直接是锁屏页（不再闪现主界面）。
    @State private var isUnlocked: Bool = !UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled)
    @State private var showBiometric: Bool = false
    @State private var backgroundTime: Date?
    @State private var isBackgrounded: Bool = false
    /// App 级多会话管理器：切换 Tab 不断连
    @State private var sessionManager = TerminalSessionManager()
    /// 锁屏态收到的 Deep Link：认证成功后才允许跳转
    @State private var pendingDeepLink: DeepLinkRoute?

    enum Tab: String, CaseIterable {
        case servers = "Servers"
        case terminal = "Terminal"
        case settings = "Settings"
    }

    var body: some View {
        Group {
            if isUnlocked {
                unlockedContent
                    .environment(\.terminalSessionManager, sessionManager)
            } else {
                LockScreenView(isUnlocked: $isUnlocked)
            }
        }
        // 为 NXStatusDot / NXTagCapsule 等组件注入随深浅模式变化的调色板
        .nxPaletteProvider()
        // 切到后台时遮挡敏感内容，防止系统快照泄露终端/服务器信息
        .overlay {
            if isBackgrounded {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            checkBiometricLock()
            sessionManager.configureSessions(with: modelContext)
            // 网络切换感知（Wi-Fi ↔ 蜂窝 / 断网）供会话状态栏给出清晰的断线原因
            NetworkMonitor.shared.start()
            // 已获授权的历史用户无需再进设置页也能收到通知
            Task { await NotificationService.shared.refreshAuthorizationStatus() }
        }
        // Widget / URL Scheme 直达会话；锁屏态先认证后跳转
        .onOpenURL { url in handleDeepLink(url) }
        .onChange(of: isUnlocked) { _, unlocked in
            if unlocked { consumePendingDeepLink() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhase(newPhase)
        }
        // 服务器删除时同步关闭对应会话，避免孤儿连接
        .onReceive(NotificationCenter.default.publisher(for: .nexusShellDidDeleteServer)) { output in
            guard let deletedId = output.object as? UUID else { return }
            sessionManager.handleServerDeleted(id: deletedId)
        }
    }

    @ViewBuilder
    private var unlockedContent: some View {
        if horizontalSizeClass == .regular {
            NavigationSplitView {
                List(selection: $selectedRootSection) {
                    ForEach(Tab.allCases, id: \.self) { section in
                        Label(section.rawValue, systemImage: icon(for: section)).tag(section)
                    }
                }
                .navigationTitle("Nexus Shell")
                .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 300)
            } detail: {
                detailContent(for: selectedRootSection ?? .servers)
            }
        } else {
            TabView(selection: $selectedTab) {
                serverList
                    .tabItem { Label("Servers", systemImage: "server.rack") }
                    .tag(Tab.servers)
                terminalWorkspace
                    .tabItem { Label("Terminal", systemImage: "terminal") }
                    .tag(Tab.terminal)
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                    .tag(Tab.settings)
            }
            .tint(.accentColor)
        }
    }

    private var serverList: some View {
        ServerListView(onOpenTerminal: { server in
            _ = sessionManager.session(for: server)
            sessionManager.configureSessions(with: modelContext)
            selectedTab = .terminal
            selectedRootSection = .terminal
        })
    }

    private var terminalWorkspace: some View {
        TerminalWorkspaceView(
            sessionManager: sessionManager,
            onGoToServers: {
                selectedTab = .servers
                selectedRootSection = .servers
            },
            onLock: {
                // Cmd+L：仅在开启生物识别锁时可用，立即锁屏并走一次认证
                guard UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled) else { return }
                isUnlocked = false
                checkBiometricLock()
            }
        )
    }

    @ViewBuilder
    private func detailContent(for section: Tab) -> some View {
        switch section {
        case .servers: serverList
        case .terminal: terminalWorkspace
        case .settings: SettingsView()
        }
    }

    private func icon(for section: Tab) -> String {
        switch section {
        case .servers: return "server.rack"
        case .terminal: return "terminal"
        case .settings: return "gearshape.fill"
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            isBackgrounded = false
            let biometricEnabled = UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled)
            guard biometricEnabled, let backgroundTime else {
                self.backgroundTime = nil
                return
            }
            // 注册默认值后 cold start 必为有效秒数；只有用户显式选择 Never 才会存 0
            let timeout = UserDefaults.standard.double(forKey: AppDefaults.Keys.autoLockTimeout)
            if timeout > 0, Date().timeIntervalSince(backgroundTime) >= timeout {
                isUnlocked = false
                checkBiometricLock()
            }
            self.backgroundTime = nil
        } else {
            // .inactive / .background 均遮挡内容
            isBackgrounded = true
            if phase == .background {
                backgroundTime = Date()
                // 进入后台立即收口端口转发监听，避免遗留本地端口占用
                Task { await PortForwardService.shared.stopAllTunnels() }
            }
        }
    }

    // MARK: - Deep Link

    private func handleDeepLink(_ url: URL) {
        guard let route = DeepLinkRoute.parse(url) else {
            AppLogger.ui.warning("Ignored unsupported deep link")
            return
        }
        // 锁屏态绝不提前建会话：先记住目标，认证成功后才落地到终端
        guard !UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled) || isUnlocked else {
            pendingDeepLink = route
            if !showBiometric { checkBiometricLock() }
            return
        }
        open(route: route)
    }

    private func consumePendingDeepLink() {
        guard let route = pendingDeepLink else { return }
        pendingDeepLink = nil
        open(route: route)
    }

    private func open(route: DeepLinkRoute) {
        guard case .connect(let serverID) = route else { return }
        let identifier = serverID
        let descriptor = FetchDescriptor<Server>(predicate: #Predicate { $0.id == identifier })
        guard let server = try? modelContext.fetch(descriptor).first else {
            AppLogger.ui.warning("Deep link referenced an unknown server")
            return
        }
        _ = sessionManager.session(for: server)
        sessionManager.configureSessions(with: modelContext)
        selectedTab = .terminal
        selectedRootSection = .terminal
    }

    private func checkBiometricLock() {
        let biometricEnabled = UserDefaults.standard.bool(forKey: AppDefaults.Keys.biometricEnabled)
        if biometricEnabled {
            showBiometric = true
            Task { @MainActor in
                do {
                    let success = try await BiometricService.shared.authenticate(reason: String(localized: "Unlock Nexus Shell"))
                    // 认证返回 false 也保持锁屏，绝不静默放行
                    isUnlocked = success
                    if !success {
                        AppLogger.auth.warning("Biometric authentication returned false; staying locked")
                    }
                } catch {
                    // 失败 / 取消一律不解锁
                    isUnlocked = false
                    AppLogger.auth.error("Biometric unlock failed: \(error.localizedDescription)")
                }
                showBiometric = false
            }
        } else {
            isUnlocked = true
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, SSHKey.self, HealthCheckRule.self, PortForwardRule.self])
}
