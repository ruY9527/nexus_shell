import SwiftUI
import SwiftData

@MainActor
struct TerminalView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: TerminalViewModel
    @State private var showQuickCommands: Bool = false
    @State private var showCommandHistory: Bool = false
    @State private var showEditServer: Bool = false
    @State private var fontSize: Double = 14
    @State private var fontName: String = "Menlo"
    @State private var theme: TerminalTheme = TerminalThemeStore.current
    /// PTY 尺寸防抖任务：窗口旋转 / 字号变化合并到一次 resize
    @State private var resizeTask: Task<Void, Never>?
    /// 延迟聚焦任务：避免与页面转场 / 弹窗关闭竞争导致软件键盘弹不出
    @State private var focusTask: Task<Void, Never>?
    /// 共享输入框焦点状态（由终端输出区点击、连接成功、工具栏统一控制）
    @FocusState private var isInputFocused: Bool

    let server: Server
    /// 独立路径（导航 push）退出时断开；共享会话路径切换 Tab 时保持连接不断开。
    private let disconnectOnDisappear: Bool

    init(server: Server) {
        self.server = server
        self.disconnectOnDisappear = true
        // 独立使用（预览/旧路径）：只创建一次 ViewModel；ModelContext 在 onAppear 通过 configure 注入
        _viewModel = State(initialValue: TerminalViewModel(server: server))
    }

    /// 由 TerminalSessionManager 注入已存在的共享会话，切换 Tab 不重建、不断连。
    init(server: Server, viewModel: TerminalViewModel, disconnectOnDisappear: Bool = false) {
        self.server = server
        self.disconnectOnDisappear = disconnectOnDisappear
        _viewModel = State(initialValue: viewModel)
    }

    /// 连接失败诊断卡片
    @ViewBuilder
    private func failureCard(_ error: String) -> some View {
        let palette = NexusTheme.palette(colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.error)
                Text("Connection Failed")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
            }
            Text(error)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(3)
            HStack(spacing: 10) {
                Button {
                    HapticManager.impact(.medium)
                    Task { await viewModel.reconnect() }
                } label: {
                    Label("Retry Connection", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.brand)

                Button {
                    showEditServer = true
                } label: {
                    Label("Edit Server", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(palette.error.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(palette.error.opacity(0.3), lineWidth: 0.5)
        }
    }

    /// 防抖同步 PTY 尺寸：150ms 内的多次变化合并为一次 resize
    @MainActor
    private func scheduleResize(width: CGFloat, height: CGFloat, immediate: Bool = false) {
        resizeTask?.cancel()
        let cols = max(Int(width / (fontSize * 0.6)), 40)
        let rows = max(Int(height / (fontSize * 1.4)), 10)
        if immediate {
            viewModel.resizeTerminal(width: cols, height: rows)
        } else {
            resizeTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                viewModel.resizeTerminal(width: cols, height: rows)
            }
        }
    }

    /// 延迟激活输入框焦点，避免被 Tab 切换、导航转场或 TOFU 弹窗关闭吞掉键盘弹出
    @MainActor
    private func requestKeyboardFocus(delayNanoseconds: UInt64 = 150_000_000) {
        guard viewModel.pendingHostKey == nil,
              !showQuickCommands,
              !showCommandHistory,
              !showEditServer else { return }
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled,
                  viewModel.pendingHostKey == nil,
                  !showQuickCommands,
                  !showCommandHistory,
                  !showEditServer else { return }
            isInputFocused = true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ConnectionStatusBar(viewModel: viewModel)

            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        // 连接失败诊断卡片：提供重试与直接编辑配置入口
                        if let error = viewModel.errorMessage, !viewModel.isConnected {
                            failureCard(error)
                                .padding(.horizontal, 8)
                                .padding(.top, 8)
                        }

                        // LazyVStack 分行渲染：避免把整屏拼成一个巨大的 AttributedString
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(viewModel.buffer.lines) { line in
                                Text(line.attributedString)
                                    .textSelection(.enabled)
                                    .lineSpacing(0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            // 锚点：滚动到底部
                            Color.clear.frame(height: 1).id("terminal-bottom")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isInputFocused = true
                    }
                    .onChange(of: viewModel.buffer.lineCount) {
                        withAnimation(.easeOut(duration: 0.1)) {
                            proxy.scrollTo("terminal-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: isInputFocused) { _, focused in
                        if focused {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("terminal-bottom", anchor: .bottom)
                            }
                        }
                    }
                }
                .onAppear {
                    scheduleResize(width: geometry.size.width, height: geometry.size.height, immediate: true)
                }
                .onChange(of: geometry.size) { _, newSize in
                    scheduleResize(width: newSize.width, height: newSize.height)
                }
                .onChange(of: fontSize) { _, newSize in
                    viewModel.applyFont(name: fontName, size: newSize)
                    scheduleResize(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .background(theme.background)

            TerminalToolbar(viewModel: viewModel, isInputFocused: $isInputFocused)
        }
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showQuickCommands = true
                    } label: {
                        Label("Quick Commands", systemImage: "bolt.fill")
                    }

                    Button {
                        showCommandHistory = true
                    } label: {
                        Label("Command History", systemImage: "clock.fill")
                    }

                    Divider()

                    Button {
                        fontSize = max(10, fontSize - 1)
                        UserDefaults.standard.set(fontSize, forKey: "terminal_font_size")
                    } label: {
                        Label("Decrease Font", systemImage: "textformat.size.smaller")
                    }

                    Button {
                        fontSize = min(24, fontSize + 1)
                        UserDefaults.standard.set(fontSize, forKey: "terminal_font_size")
                    } label: {
                        Label("Increase Font", systemImage: "textformat.size.larger")
                    }

                    Divider()

                    Button {
                        Task { await viewModel.reconnect() }
                    } label: {
                        Label("Reconnect", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(viewModel.isConnecting)

                    Button(role: .destructive) {
                        viewModel.disconnect()
                        dismiss()
                    } label: {
                        Label("Disconnect", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showQuickCommands) {
            QuickCommandsSheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showCommandHistory) {
            CommandHistorySheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showEditServer) {
            NavigationStack {
                ServerEditView(server: server, modelContext: modelContext) { _ in
                    viewModel.errorMessage = nil
                }
            }
        }
        .onAppear {
            let defaults = UserDefaults.standard
            let savedFontSize = defaults.double(forKey: "terminal_font_size")
            if savedFontSize > 0 { fontSize = savedFontSize }
            fontName = defaults.string(forKey: "terminal_font_name") ?? "Menlo"
            theme = TerminalThemeStore.current

            // 注入 context 后仅首次自动连接，绝不重建 ViewModel
            viewModel.configure(modelContext: modelContext)
            viewModel.applyFont(name: fontName, size: fontSize)
            viewModel.applyTheme(theme)
            Task { await viewModel.connectOnce() }
            if viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        // 连接成功（含 TOFU 确认后重连成功）时自动唤起键盘
        .onChange(of: viewModel.isConnected) { _, connected in
            if connected {
                requestKeyboardFocus()
            }
        }
        // 从快捷命令 / 历史命令面板返回后自动恢复键盘焦点
        .onChange(of: showQuickCommands) { _, presented in
            if !presented && viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        .onChange(of: showCommandHistory) { _, presented in
            if !presented && viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        // 主题即时切换：无需重建会话
        .onReceive(NotificationCenter.default.publisher(for: TerminalThemeStore.didChangeNotification)) { _ in
            theme = TerminalThemeStore.current
            viewModel.applyTheme(theme)
        }
        .onDisappear {
            resizeTask?.cancel()
            focusTask?.cancel()
            // 仅独立路径（导航退出）主动断开；共享会话切 Tab 时保持连接
            if disconnectOnDisappear { viewModel.disconnect() }
        }
        // Host Key TOFU 确认弹窗
        .alert(item: Binding(
            get: { viewModel.pendingHostKey.map { HostKeyAlert(decision: $0) } },
            set: { _ in viewModel.pendingHostKey = nil }
        )) { alertItem in
            hostKeyAlert(alertItem.decision)
        }
        // 服务器被删除时立即断开对应会话并退出终端页，避免孤儿连接残留
        .onReceive(NotificationCenter.default.publisher(for: .nexusShellDidDeleteServer)) { output in
            guard let deletedId = output.object as? UUID, deletedId == server.id else { return }
            viewModel.disconnect()
            dismiss()
        }
    }
}

/// 包装 HostKeyDecision 以适配 .alert(item:)（需 Identifiable）
private struct HostKeyAlert: Identifiable {
    let decision: HostKeyDecision
    var id: String {
        switch decision {
        case .newHost(let h, let p, let f): return "new-\(h)-\(p)-\(f)"
        case .changed(let h, let p, _, let f): return "changed-\(h)-\(p)-\(f)"
        }
    }
}

extension TerminalView {
    private func hostKeyAlert(_ decision: HostKeyDecision) -> Alert {
        switch decision {
        case .newHost(let host, let port, let fingerprint):
            return Alert(
                title: Text(String(localized: "New Host Key", comment: "Host key alert title")),
                message: Text(String(localized: "First time connecting to \(host):\(port).\nFingerprint: \(fingerprint)\nTrust this host?", comment: "Host key first trust message")),
                primaryButton: .default(Text(String(localized: "Trust", comment: "Trust host key"))) {
                    Task { await viewModel.trustHostKeyAndReconnect(decision) }
                },
                secondaryButton: .cancel(Text(String(localized: "Cancel", comment: "Cancel button"))) {
                    viewModel.rejectHostKey()
                }
            )
        case .changed(let host, let port, let previous, let current):
            return Alert(
                title: Text(String(localized: "Host Key Changed", comment: "Host key changed title")),
                message: Text(String(localized: "WARNING: The host key for \(host):\(port) changed. This may indicate a man-in-the-middle attack.\nPrevious: \(previous)\nCurrent: \(current)\nDo you trust the new key?", comment: "Host key changed warning")),
                primaryButton: .destructive(Text(String(localized: "Trust New Key", comment: "Trust changed key"))) {
                    Task { await viewModel.trustHostKeyAndReconnect(decision) }
                },
                secondaryButton: .cancel(Text(String(localized: "Cancel", comment: "Cancel button"))) {
                    viewModel.rejectHostKey()
                }
            )
        }
    }
}

@MainActor
struct ConnectionStatusBar: View {
    @Bindable var viewModel: TerminalViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            NXStatusDot(status: status)
            Text(viewModel.statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)

            Spacer()

            Text(server.displayAddress)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.muted)
                .lineLimit(1)

            // 断线时显示 Reconnect 胶囊
            if !viewModel.isConnected && !viewModel.isConnecting {
                Button {
                    HapticManager.impact(.light)
                    Task { await viewModel.reconnect() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Reconnect")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.brand)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.elevated)
    }

    private var status: NXConnectionStatus {
        if viewModel.isConnected { return .connected }
        if viewModel.isConnecting { return .connecting }
        return .disconnected
    }

    private var server: Server { viewModel.server }
}

@MainActor
struct QuickCommandsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: TerminalViewModel
    @State private var searchText = ""

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var filtered: [QuickCommand] {
        let all = viewModel.quickCommands
        if searchText.isEmpty { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.command.localizedCaseInsensitiveContains(searchText)
        }
    }

    private struct CommandGroup: Identifiable {
        let category: String
        let commands: [QuickCommand]
        var id: String { category }
    }

    private var grouped: [CommandGroup] {
        let categories = Array(Set(filtered.map { $0.category })).sorted()
        return categories.map { cat in CommandGroup(category: cat, commands: filtered.filter { $0.category == cat }) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No Quick Commands",
                        systemImage: "bolt.slash",
                        description: Text("No commands match your search")
                    )
                } else {
                    List {
                        ForEach(grouped) { group in
                            Section(group.category) {
                                ForEach(group.commands) { command in
                                    commandRow(command)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText, prompt: "Search commands...")
            .navigationTitle(Text("Quick Commands", comment: "Sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
        }
    }

    /// 点击行：填入输入框（不自动执行）；右侧独立播放按钮直接执行。
    private func commandRow(_ command: QuickCommand) -> some View {
        HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                viewModel.currentInput = command.command
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: command.icon)
                        .foregroundStyle(palette.brandAccent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(command.name).font(.body).foregroundStyle(palette.primaryText)
                        Text(command.command).font(NexusTheme.mono(11)).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.impact(.medium)
                viewModel.sendCommand(command.command)
                dismiss()
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.connected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Execute")
        }
    }
}

@MainActor
struct CommandHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: TerminalViewModel
    @State private var searchText = ""

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var filtered: [String] {
        let all = viewModel.recentCommands
        if searchText.isEmpty { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No History",
                        systemImage: "clock",
                        description: Text("Commands you run will appear here")
                    )
                } else {
                    List {
                        ForEach(filtered, id: \.self) { command in
                            historyRow(command)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText, prompt: "Search history...")
            .navigationTitle(Text("Command History", comment: "Sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
        }
    }

    private func historyRow(_ command: String) -> some View {
        HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                viewModel.currentInput = command
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(palette.muted)
                    Text(command).font(NexusTheme.mono(13)).foregroundStyle(palette.primaryText)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.impact(.medium)
                viewModel.sendCommand(command)
                dismiss()
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.connected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Execute")

            Button(role: .destructive) {
                viewModel.deleteHistoryCommand(command)
            } label: {
                Image(systemName: "trash").font(.caption).foregroundStyle(palette.error)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")
        }
    }
}

#Preview {
    NavigationStack {
        TerminalView(server: .preview)
    }
    .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self])
}
