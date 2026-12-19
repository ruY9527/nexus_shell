import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor
struct TerminalView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: TerminalViewModel
    @State private var showQuickCommands: Bool = false
    @State private var showCommandHistory: Bool = false
    @State private var showEditServer: Bool = false
    @State private var showFileBrowser: Bool = false
    @State private var showServerMonitor: Bool = false
    @State private var showServiceControl: Bool = false
    @State private var showLogTailer: Bool = false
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
              !showEditServer,
              !showFileBrowser,
              !showServerMonitor,
              !showServiceControl,
              !showLogTailer,
              !viewModel.showSearchBar else { return }
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled,
                  viewModel.pendingHostKey == nil,
                  !showQuickCommands,
                  !showCommandHistory,
                  !showEditServer,
                  !showFileBrowser,
                  !showServerMonitor,
                  !showServiceControl,
                  !showLogTailer,
                  !viewModel.showSearchBar else { return }
            isInputFocused = true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ConnectionStatusBar(viewModel: viewModel)
            if viewModel.showSearchBar {
                TerminalSearchBar(viewModel: viewModel)
            }

            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        // 连接失败诊断卡片：提供重试与直接编辑配置入口
                        if let error = viewModel.errorMessage, !viewModel.isConnected {
                            ConnectionFailureCard(
                                error: error,
                                onRetry: { HapticManager.impact(.medium); Task { await viewModel.reconnect() } },
                                onEdit: { showEditServer = true }
                            )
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
                                    .background(
                                        viewModel.isCurrentMatch(line)
                                        ? theme.foreground.opacity(0.18)
                                        : (viewModel.isMatched(line) ? theme.foreground.opacity(0.08) : .clear)
                                    )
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
                    .onChange(of: viewModel.currentMatchLineID) { _, lineID in
                        guard let lineID else { return }
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(lineID, anchor: .center)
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
                        viewModel.showSearchBar.toggle()
                        if !viewModel.showSearchBar { viewModel.closeSearch() }
                    } label: {
                        Label("Search Output", systemImage: "magnifyingglass")
                    }

                    Button {
                        viewModel.exportLog(includeEmptyLines: true, useTextExtension: false)
                    } label: {
                        Label("Export Log (.log)", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        viewModel.exportLog(includeEmptyLines: false, useTextExtension: true)
                    } label: {
                        Label("Export Non-empty Lines (.txt)", systemImage: "square.and.arrow.up.on.square")
                    }

                    Divider()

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

                    Button {
                        showFileBrowser = true
                    } label: {
                        Label("Open SFTP Files", systemImage: "folder")
                    }

                    Button {
                        showServerMonitor = true
                    } label: {
                        Label("Live Monitor", systemImage: "gauge.with.dots.needle.67percent")
                    }

                    Button {
                        showServiceControl = true
                    } label: {
                        Label("Services & Containers", systemImage: "shippingbox")
                    }

                    Button {
                        showLogTailer = true
                    } label: {
                        Label("Log Tailer", systemImage: "doc.text.magnifyingglass")
                    }

                    Divider()

                    Button {
                        fontSize = max(10, fontSize - 1)
                        UserDefaults.standard.set(fontSize, forKey: AppDefaults.Keys.terminalFontSize)
                    } label: {
                        Label("Decrease Font", systemImage: "textformat.size.smaller")
                    }

                    Button {
                        fontSize = min(24, fontSize + 1)
                        UserDefaults.standard.set(fontSize, forKey: AppDefaults.Keys.terminalFontSize)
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
        .sheet(isPresented: $showFileBrowser) {
            TerminalSFTPSheet(server: viewModel.server)
        }
        .sheet(isPresented: $showServerMonitor) {
            ServerMonitorView(server: viewModel.server)
        }
        .sheet(isPresented: $showServiceControl) {
            ServiceControlView(server: viewModel.server)
        }
        .sheet(isPresented: $showLogTailer) {
            LogTailerView(server: viewModel.server)
        }
        .fileExporter(
            isPresented: Binding(
                get: { viewModel.exportData != nil },
                set: { if !$0 { viewModel.exportData = nil } }
            ),
            document: viewModel.exportData.map { DataFileDocument(data: $0) },
            contentType: .plainText,
            defaultFilename: viewModel.exportFilename
        ) { result in
            if case .failure(let error) = result { viewModel.errorMessage = error.localizedDescription }
            viewModel.exportData = nil
        }
        .onAppear {
            let defaults = UserDefaults.standard
            let savedFontSize = defaults.double(forKey: AppDefaults.Keys.terminalFontSize)
            if savedFontSize > 0 { fontSize = savedFontSize }
            fontName = defaults.string(forKey: AppDefaults.Keys.terminalFontName) ?? "Menlo"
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
        // Cmd + / - / 0 调整字号：所有窗格同步应用（字号真源是 UserDefaults）
        .onReceive(NotificationCenter.default.publisher(for: .nexusShellTerminalFontDidChange)) { note in
            let size = (note.object as? Double) ?? TerminalFontSwitcher.currentSize()
            fontSize = min(TerminalFontSwitcher.maximum, max(TerminalFontSwitcher.minimum, size))
            viewModel.applyFont(name: fontName, size: fontSize)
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
        .onChange(of: showFileBrowser) { _, presented in
            if !presented && viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        .onChange(of: showServerMonitor) { _, presented in
            if !presented && viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        .onChange(of: showServiceControl) { _, presented in
            if !presented && viewModel.isConnected {
                requestKeyboardFocus()
            }
        }
        .onChange(of: showLogTailer) { _, presented in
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
        // Host Key TOFU 确认弹窗（共享实现）
        .hostKeyConfirmation(
            decision: viewModel.pendingHostKey,
            onTrust: { decision in Task { await viewModel.trustHostKeyAndReconnect(decision) } },
            onReject: { viewModel.rejectHostKey() },
            onDismiss: { viewModel.pendingHostKey = nil }
        )
        // 服务器被删除时立即断开对应会话并退出终端页，避免孤儿连接残留
        .onReceive(NotificationCenter.default.publisher(for: .nexusShellDidDeleteServer)) { output in
            guard let deletedId = output.object as? UUID, deletedId == server.id else { return }
            viewModel.disconnect()
            dismiss()
        }
    }
}

#Preview {
    NavigationStack {
        TerminalView(server: .preview)
    }
    .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, HealthCheckRule.self, PortForwardRule.self])
}
