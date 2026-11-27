import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Tab = .servers
    // 冷启动即按锁屏配置决定初始状态：
    // 未开启锁屏 → 直接进主界面（不再闪现锁屏页）；已开启 → 直接是锁屏页（不再闪现主界面）。
    @State private var isUnlocked: Bool = !UserDefaults.standard.bool(forKey: "biometric_enabled")
    @State private var showBiometric: Bool = false
    @State private var backgroundTime: Date?
    @State private var isBackgrounded: Bool = false

    enum Tab: String, CaseIterable {
        case servers = "Servers"
        case terminal = "Terminal"
        case settings = "Settings"
    }

    var body: some View {
        Group {
            if isUnlocked {
                TabView(selection: $selectedTab) {
                    ServerListView()
                        .tabItem {
                            Label("Servers", systemImage: "server.rack")
                        }
                        .tag(Tab.servers)

                    TerminalPlaceholderView()
                        .tabItem {
                            Label("Terminal", systemImage: "terminal")
                        }
                        .tag(Tab.terminal)

                    SettingsView()
                        .tabItem {
                            Label("Settings", systemImage: "gearshape.fill")
                        }
                        .tag(Tab.settings)
                }
                .tint(.accentColor)
            } else {
                LockScreenView(isUnlocked: $isUnlocked)
            }
        }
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
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhase(newPhase)
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            isBackgrounded = false
            let biometricEnabled = UserDefaults.standard.bool(forKey: "biometric_enabled")
            guard biometricEnabled, let backgroundTime else {
                self.backgroundTime = nil
                return
            }
            // 注册默认值后 cold start 必为有效秒数；只有用户显式选择 Never 才会存 0
            let timeout = UserDefaults.standard.double(forKey: "auto_lock_timeout")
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
            }
        }
    }

    private func checkBiometricLock() {
        let biometricEnabled = UserDefaults.standard.bool(forKey: "biometric_enabled")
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

struct LockScreenView: View {
    @Binding var isUnlocked: Bool
    @State private var showError: Bool = false
    @State private var errorMessage: String = ""

    var body: some View {
        VStack(spacing: 32) {
            Image(systemName: "lock.fill")
                .font(.system(size: 64))
                .foregroundStyle(.blue)

            Text("Nexus Shell")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("Authenticate to continue")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button {
                Task { @MainActor in
                    do {
                        let success = try await BiometricService.shared.authenticate(reason: String(localized: "Unlock Nexus Shell"))
                        if success {
                            isUnlocked = true
                        } else {
                            errorMessage = String(localized: "Authentication failed")
                            showError = true
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                        showError = true
                    }
                }
            } label: {
                Label(
                    String(localized: "Unlock with \(BiometricService.shared.biometricType.displayName)"),
                    systemImage: BiometricService.shared.biometricType.iconName
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.blue)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal, 32)

            Button("Use Password") {
                Task { @MainActor in
                    do {
                        // 走系统设备密码认证，不再直接放行
                        let success = try await BiometricService.shared.authenticateWithDevicePasscode(
                            reason: String(localized: "Unlock Nexus Shell")
                        )
                        if success {
                            isUnlocked = true
                        } else {
                            errorMessage = String(localized: "Authentication failed")
                            showError = true
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                        showError = true
                    }
                }
            }
            .font(.subheadline)
        }
        .alert("Authentication Error", isPresented: $showError) {
            Button("OK") { showError = false }
        } message: {
            Text(errorMessage)
        }
    }
}

struct TerminalPlaceholderView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var recentServers: [Server] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "terminal")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)

                Text("Select a server to start")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Text("Go to Servers tab and tap on a server to open a terminal session")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if !recentServers.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Recent Connections")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        ForEach(recentServers) { server in
                            NavigationLink {
                                TerminalView(server: server)
                            } label: {
                                HStack(spacing: 12) {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color(hex: server.color))
                                        .frame(width: 36, height: 36)
                                        .overlay {
                                            Image(systemName: "server.rack")
                                                .foregroundStyle(.white)
                                                .font(.caption)
                                        }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(server.name)
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                        Text(server.displayAddress)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.horizontal)
                }
            }
            .navigationTitle("Terminal")
            .onAppear { loadRecentServers() }
        }
    }

    private func loadRecentServers() {
        let descriptor = FetchDescriptor<Server>(
            predicate: #Predicate { $0.lastConnected != nil },
            sortBy: [SortDescriptor(\.lastConnected, order: .reverse)]
        )
        do {
            recentServers = Array(try modelContext.fetch(descriptor).prefix(5))
        } catch {
            AppLogger.database.error("Failed to fetch recent servers: \(error.localizedDescription)")
            recentServers = []
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self])
}
