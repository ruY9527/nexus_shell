import SwiftUI
import SwiftData

@MainActor
struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: SettingsViewModel?
    @State private var showClearHistory: Bool = false
    @State private var showResetDefaults: Bool = false
    @State private var themeID: String = TerminalThemeStore.currentID
    @State private var editingCommand: QuickCommand?
    @State private var addingCommand: Bool = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    /// 从 Bundle 动态读取版本信息，不再硬编码 1.0.0 / 1
    private var versionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    private var buildString: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    List {
                        brandCard(viewModel)

                        securitySection(viewModel)

                        terminalAppearanceSection(viewModel)

                        sshSection(viewModel)

                        quickCommandsSection(viewModel)

                        appearanceSection(viewModel)

                        dataSection

                        aboutSection
                    }
                } else {
                    ProgressView("Loading...")
                }
            }
            .navigationTitle("Settings")
            .background(palette.surfaceCanvas)
            // 持久化 / 生物识别验证失败的统一 UI 反馈
            .alert("Error", isPresented: Binding(
                get: { viewModel?.errorMessage != nil },
                set: { if !$0 { viewModel?.errorMessage = nil } }
            )) {
                Button("OK") { viewModel?.errorMessage = nil }
            } message: {
                Text(viewModel?.errorMessage ?? "")
            }
            .alert("Clear History?", isPresented: $showClearHistory) {
                Button("Cancel", role: .cancel) { }
                Button("Clear", role: .destructive) { viewModel?.clearAllHistory() }
            } message: {
                Text("This will permanently delete all command history.")
            }
            .alert("Reset Settings?", isPresented: $showResetDefaults) {
                Button("Cancel", role: .cancel) { }
                Button("Reset", role: .destructive) {
                    // 重置会关闭安全锁，先做身份核验；失败则保持设置不变
                    Task { _ = (await viewModel?.resetToDefaultsWithAuthentication()) ?? false }
                }
            } message: {
                Text("This will reset all settings to their default values.")
            }
            .sheet(isPresented: $addingCommand) {
                if let viewModel {
                    NavigationStack {
                        QuickCommandEditorView(viewModel: viewModel, editing: nil)
                    }
                }
            }
            .sheet(item: $editingCommand) { command in
                if let viewModel {
                    NavigationStack {
                        QuickCommandEditorView(viewModel: viewModel, editing: command)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: TerminalThemeStore.didChangeNotification)) { _ in
                themeID = TerminalThemeStore.currentID
            }
            .onAppear {
                if viewModel == nil {
                    viewModel = SettingsViewModel(modelContext: modelContext)
                }
                themeID = TerminalThemeStore.currentID
            }
        }
    }

    // MARK: - 品牌卡

    private func brandCard(_ viewModel: SettingsViewModel) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(palette.auroraGradient)
                Image(systemName: "terminal.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 52, height: 52)
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Nexus Shell").font(.headline).foregroundStyle(palette.primaryText)
                Text(String(localized: "Version \(versionString) (Build \(buildString))", comment: "Settings brand version"))
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.secondaryText)
            }

            Spacer()

            // 安全状态徽章
            HStack(spacing: 4) {
                Image(systemName: viewModel.biometricEnabled ? "lock.fill" : "lock.open.fill")
                Text(viewModel.biometricEnabled ? String(localized: "Protected", comment: "Security badge") : String(localized: "Open", comment: "Security badge"))
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(viewModel.biometricEnabled ? palette.connectedTint : palette.elevated)
            .foregroundStyle(viewModel.biometricEnabled ? palette.connected : palette.muted)
            .clipShape(Capsule())
        }
        .padding(.vertical, 6)
        .listRowBackground(palette.card)
    }

    // MARK: - 安全

    private func securitySection(_ viewModel: SettingsViewModel) -> some View {
        Section("Security") {
            if viewModel.biometricType != .none {
                Toggle(isOn: Binding(
                    get: { viewModel.biometricEnabled },
                    // 传入开关目标值，两向都由 ViewModel 验证身份后再提交
                    set: { newValue in Task { await viewModel.setBiometricEnabled(newValue) } }
                )) {
                    Label(String(localized: "Lock with \(viewModel.biometricType.displayName)", comment: "Toggle label"), systemImage: "lock.fill")
                }
            }

            VStack(alignment: .leading) {
                Text("Auto-lock timeout").font(.body)
                Picker("", selection: Binding(
                    get: { viewModel.autoLockTimeout },
                    set: { viewModel.autoLockTimeout = $0; viewModel.saveSettings() }
                )) {
                    Text("1 minute").tag(TimeInterval(60))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("15 minutes").tag(TimeInterval(900))
                    Text("Never").tag(TimeInterval(0))
                }
                .pickerStyle(.segmented)
            }
        }
    }

    // MARK: - 终端外观

    private func terminalAppearanceSection(_ viewModel: SettingsViewModel) -> some View {
        Section {
            // 实时终端外观预览框
            terminalPreview(viewModel)
                .listRowInsets(EdgeInsets())

            // 横向 5 套主题卡片选择器
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(TerminalTheme.all) { theme in
                        themeCard(theme)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets())

            VStack(alignment: .leading) {
                Text(String(localized: "Font Size: \(Int(viewModel.terminalFontSize))", comment: "Settings label"))
                Slider(
                    value: Binding(
                        get: { viewModel.terminalFontSize },
                        set: { viewModel.terminalFontSize = $0; viewModel.saveSettings() }
                    ),
                    in: 10...24,
                    step: 1
                )
            }

            Picker("Font", selection: Binding(
                get: { viewModel.terminalFontName },
                set: { viewModel.terminalFontName = $0; viewModel.saveSettings() }
            )) {
                // 去掉 iOS 不存在的 Monaco，改用系统实际可用的等宽字体
                Text("SF Mono").tag("SF Mono")
                Text("Menlo").tag("Menlo")
                Text("Courier New").tag("Courier New")
                Text("Courier").tag("Courier")
            }

            Toggle(isOn: Binding(
                get: { viewModel.hapticFeedback },
                set: { viewModel.hapticFeedback = $0; viewModel.saveSettings() }
            )) {
                Label("Haptic Feedback", systemImage: "iphone.radiowaves.left.and.right")
            }
        } header: {
            Text("Terminal")
        }
    }

    private func terminalPreview(_ viewModel: SettingsViewModel) -> some View {
        let theme = TerminalThemeStore.current
        let previewFont = viewModel.terminalFontName == "SF Mono"
            ? Font.system(size: viewModel.terminalFontSize, design: .monospaced)
            : Font.custom(viewModel.terminalFontName, size: viewModel.terminalFontSize)
        return ZStack(alignment: .topLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    Text("$ ").foregroundStyle(theme.palette[4])
                    Text("ssh user@host").foregroundStyle(theme.foreground)
                    Rectangle().fill(theme.cursor).frame(width: 7, height: viewModel.terminalFontSize)
                }

                Text("Welcome to Nexus Shell").foregroundStyle(theme.palette[2])

                // 16 色色板
                HStack(spacing: 3) {
                    ForEach(0..<16, id: \.self) { i in
                        Rectangle()
                            .fill(theme.color(index: i))
                            .frame(maxWidth: .infinity)
                            .frame(height: 10)
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                }
            }
            .font(previewFont)
            .padding(14)
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .padding(.horizontal, 16)
    }

    private func themeCard(_ theme: TerminalTheme) -> some View {
        let selected = theme.id == themeID
        return Button {
            TerminalThemeStore.select(theme.id)
            themeID = theme.id
            HapticManager.selection()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    theme.background
                    HStack(spacing: 3) {
                        ForEach([1, 2, 4, 5, 6], id: \.self) { i in
                            Circle().fill(theme.color(index: i)).frame(width: 8, height: 8)
                        }
                    }
                    .padding(7)
                }
                .frame(width: 96, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Text(theme.name)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
            }
            .padding(6)
            .background(selected ? palette.brand.opacity(0.18) : palette.elevated)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? palette.brand : palette.borderSubtle, lineWidth: selected ? 2 : 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
    }

    // MARK: - SSH

    private func sshSection(_ viewModel: SettingsViewModel) -> some View {
        Section("SSH") {
            HStack {
                Text("Default Port")
                Spacer()
                TextField("22", text: Binding(
                    get: { viewModel.defaultPort },
                    set: { newValue in
                        viewModel.defaultPort = newValue.filter { $0.isNumber }
                        viewModel.saveSettings()
                    }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
            }
            if !viewModel.isDefaultPortValid {
                Text("Port must be between 1 and 65535")
                    .font(.caption)
                    .foregroundStyle(palette.error)
            }

            VStack(alignment: .leading) {
                Text(String(localized: "Connection Timeout: \(Int(viewModel.sshConnectionTimeout))s", comment: "Settings label"))
                Slider(
                    value: Binding(
                        get: { viewModel.sshConnectionTimeout },
                        set: { viewModel.sshConnectionTimeout = $0; viewModel.saveSettings() }
                    ),
                    in: 5...60,
                    step: 5
                )
            }

            VStack(alignment: .leading) {
                Text(String(localized: "Command Timeout: \(Int(viewModel.sshCommandTimeout))s", comment: "Settings label"))
                Slider(
                    value: Binding(
                        get: { viewModel.sshCommandTimeout },
                        set: { viewModel.sshCommandTimeout = $0; viewModel.saveSettings() }
                    ),
                    in: 10...120,
                    step: 10
                )
            }

            NavigationLink {
                KnownHostsView()
            } label: {
                Label("Known Hosts", systemImage: "checkmark.shield.fill")
            }
        }
    }

    // MARK: - 快捷命令（按分类展示 + 点击编辑）

    @ViewBuilder
    private func quickCommandsSection(_ viewModel: SettingsViewModel) -> some View {
        ForEach(Array(Set(viewModel.quickCommands.map { $0.category })).sorted(), id: \.self) { category in
            Section(category) {
                ForEach(viewModel.quickCommands.filter { $0.category == category }) { command in
                    Button { editingCommand = command } label: {
                        HStack {
                            Image(systemName: command.icon).foregroundStyle(palette.brandAccent)
                            VStack(alignment: .leading) {
                                Text(command.name).foregroundStyle(palette.primaryText)
                                Text(command.command)
                                    .font(NexusTheme.mono(11))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    // 先快照再删，避免实时移除导致后续索引越界
                    let items = offsets.map { viewModel.quickCommands.filter { $0.category == category }[$0] }
                    items.forEach { viewModel.deleteQuickCommand($0) }
                }
            }
        }

        Section("Quick Commands") {
            Button { addingCommand = true } label: {
                Label("Add Quick Command", systemImage: "plus")
            }
        }
    }

    // MARK: - 通用外观

    private func appearanceSection(_ viewModel: SettingsViewModel) -> some View {
        Section("Appearance") {
            Picker("Language", selection: Binding(
                get: { viewModel.language },
                set: { viewModel.language = $0; viewModel.saveSettings() }
            )) {
                ForEach(SettingsViewModel.LanguageOption.allCases, id: \.self) { option in
                    Text(option.displayName).tag(option)
                }
            }

            Picker("Color Scheme", selection: Binding(
                get: { viewModel.colorScheme },
                set: { viewModel.colorScheme = $0; viewModel.saveSettings() }
            )) {
                ForEach(SettingsViewModel.ColorSchemeOption.allCases, id: \.self) { option in
                    Text(option.displayName).tag(option)
                }
            }
        }
    }

    private var dataSection: some View {
        Section("Data") {
            NavigationLink {
                KeyVaultView()
            } label: {
                Label("SSH Key Vault", systemImage: "key.fill")
            }
            NavigationLink {
                BackupView { viewModel?.loadSettings() }
            } label: {
                Label("Backup & Restore", systemImage: "shippingbox.and.arrow.backward")
            }
            Button {
                showClearHistory = true
            } label: {
                Label("Clear Command History", systemImage: "trash").foregroundStyle(palette.error)
            }
            Button {
                showResetDefaults = true
            } label: {
                Label("Reset to Defaults", systemImage: "arrow.counterclockwise").foregroundStyle(palette.error)
            }
        }
    }

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Version")
                Spacer()
                Text(versionString).foregroundStyle(palette.secondaryText)
            }
            HStack {
                Text("Build")
                Spacer()
                Text(buildString).foregroundStyle(palette.secondaryText)
            }
            if let githubURL = URL(string: "https://github.com/nexusshell") {
                Link(destination: githubURL) {
                    Label("GitHub", systemImage: "link")
                }
            }
        }
    }
}

#Preview {
    SettingsView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, HealthCheckRule.self, PortForwardRule.self])
}
