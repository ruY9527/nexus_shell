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

@MainActor
struct LockScreenView: View {
    @Binding var isUnlocked: Bool
    @State private var showError: Bool = false
    @State private var errorMessage: String = ""

    private let bioType = BiometricService.shared.biometricType

    var body: some View {
        ZStack {
            // 暗色极光渐变背景
            LinearGradient(
                colors: [
                    Color(hex: "#0A0E17"),
                    Color(hex: "#131A27"),
                    Color(hex: "#1A1B3A")
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // 径向光晕
            RadialGradient(
                colors: [Color(hex: "#6366F1").opacity(0.35), Color.clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )
            .ignoresSafeArea()

            // 毛玻璃卡片
            VStack(spacing: 26) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(hex: "#38BDF8"), Color(hex: "#6366F1")],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .frame(width: 84, height: 84)
                        .shadow(color: Color(hex: "#6366F1").opacity(0.5), radius: 20)

                    Image(systemName: bioType.iconName)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("Nexus Shell")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Text("Authenticate to continue")
                        .font(.subheadline)
                        .foregroundStyle(Color(hex: "#93A1B5"))
                }

                Button {
                    Task { @MainActor in await unlock(usePasscode: false) }
                } label: {
                    Label(
                        String(localized: "Unlock with \(bioType.displayName)"),
                        systemImage: bioType.iconName
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(
                            colors: [Color(hex: "#38BDF8"), Color(hex: "#6366F1")],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 32)

                Button {
                    Task { @MainActor in await unlock(usePasscode: true) }
                } label: {
                    Label(String(localized: "Use Password"), systemImage: "key.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color(hex: "#93A1B5"))
                }
            }
            .padding(32)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.4), radius: 30, y: 10)
            .padding(.horizontal, 24)
        }
        .alert("Authentication Error", isPresented: $showError) {
            Button("OK") { showError = false }
        } message: {
            Text(errorMessage)
        }
    }

    /// 认证失败 / 取消一律保持锁定，绝不静默放行。
    @MainActor
    private func unlock(usePasscode: Bool) async {
        do {
            let reason = String(localized: "Unlock Nexus Shell")
            let success = usePasscode
                ? try await BiometricService.shared.authenticateWithDevicePasscode(reason: reason)
                : try await BiometricService.shared.authenticate(reason: reason)
            if success {
                isUnlocked = true
            } else {
                errorMessage = String(localized: "Authentication failed")
                showError = true
                AppLogger.auth.warning("Unlock verification returned false; staying locked")
            }
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            AppLogger.auth.error("Unlock failed: \(error.localizedDescription)")
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, SSHKey.self, HealthCheckRule.self, PortForwardRule.self])
}
