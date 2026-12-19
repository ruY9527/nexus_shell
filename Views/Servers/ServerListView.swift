import SwiftUI
import SwiftData
import UIKit

@MainActor
struct ServerListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.terminalSessionManager) private var sessionManager
    @State private var viewModel: ServerListViewModel?
    @State private var sheetMode: ServerSheetMode?
    @State private var selectedServer: Server?
    @State private var showTerminal: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var serverToDelete: Server?
    @State private var fileBrowserServer: Server?
    @State private var portForwardServer: Server?
    @State private var monitorServer: Server?
    @State private var serviceControlServer: Server?
    @State private var logTailerServer: Server?
    @State private var showBatchCommand = false
    @State private var showHealthCheck = false
    @State private var healthCheckServerID: UUID?
    @State private var healthViewModel: HealthCheckViewModel?
    /// 分组编辑状态
    @State private var groupSheetMode: GroupSheetMode?
    @State private var groupToDelete: ServerGroup?

    var onOpenTerminal: (@MainActor (Server) -> Void)?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private func openTerminal(_ server: Server) {
        if let onOpenTerminal {
            onOpenTerminal(server)
        } else {
            selectedServer = server
            showTerminal = true
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    serverListContent(vm: viewModel)
                } else {
                    ProgressView("Loading...")
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle("Servers")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            healthCheckServerID = nil
                            showHealthCheck = true
                        } label: {
                            Label("Health Check", systemImage: "waveform.path.ecg")
                        }
                        .disabled(viewModel?.servers.isEmpty ?? true)

                        Button {
                            showBatchCommand = true
                        } label: {
                            Label("Batch Command", systemImage: "play.rectangle.on.rectangle")
                        }
                        .disabled(viewModel?.servers.isEmpty ?? true)

                        Button {
                            groupSheetMode = .add
                        } label: {
                            Label("New Group", systemImage: "folder.badge.plus")
                        }

                        Button {
                            sheetMode = .add
                        } label: {
                            Label("Add Server", systemImage: "plus.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(String(localized: "More Actions"))

                    Button {
                        sheetMode = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(String(localized: "Add Server"))
                }
            }
            .searchable(text: searchTextBinding, prompt: "Search servers...")
            .sheet(item: $sheetMode) { mode in
                NavigationStack {
                    ServerEditView(server: mode.server, modelContext: modelContext) { _ in
                        viewModel?.loadServers()
                    }
                }
            }
            .sheet(item: $groupSheetMode) { mode in
                NavigationStack {
                    GroupEditorSheet(mode: mode, viewModel: viewModel)
                }
            }
            .sheet(item: $fileBrowserServer) { server in
                FileBrowserView(server: server)
            }
            .sheet(item: $portForwardServer) { server in
                PortForwardView(server: server)
            }
            .sheet(item: $monitorServer) { server in
                ServerMonitorView(server: server, onOpenTerminal: { openTerminal(server) })
            }
            .sheet(item: $serviceControlServer) { server in
                ServiceControlView(server: server)
            }
            .sheet(item: $logTailerServer) { server in
                LogTailerView(server: server)
            }
            .sheet(isPresented: $showBatchCommand) {
                BatchCommandView(servers: viewModel?.servers ?? [])
            }
            .sheet(isPresented: $showHealthCheck) {
                HealthCheckSheet(
                    servers: viewModel?.servers ?? [],
                    preselectedServerID: healthCheckServerID,
                    onOpenTerminal: { server in openTerminal(server) }
                )
            }
            .navigationDestination(isPresented: $showTerminal) {
                if let selectedServer {
                    TerminalView(server: selectedServer)
                }
            }
            .confirmationDialog("Delete Server?", isPresented: $showDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    if let server = serverToDelete { viewModel?.deleteServer(server) }
                }
            } message: {
                Text("Are you sure you want to delete this server? This action cannot be undone.")
            }
            .confirmationDialog("Delete Group?", isPresented: Binding(
                get: { groupToDelete != nil },
                set: { if !$0 { groupToDelete = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let group = groupToDelete { viewModel?.deleteGroup(group) }
                }
            } message: {
                Text("Servers in this group will be moved to ungrouped. This action cannot be undone.")
            }
            .onAppear {
                if healthViewModel == nil {
                    healthViewModel = HealthCheckViewModel(modelContext: modelContext)
                }
                if viewModel == nil {
                    viewModel = ServerListViewModel(modelContext: modelContext)
                    viewModel?.loadServers()
                } else {
                    viewModel?.loadServers()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .nexusShellDataDidSave)) { _ in
                viewModel?.loadServers()
            }
            .alert("Error", isPresented: Binding(
                get: { viewModel?.errorMessage != nil },
                set: { if !$0 { viewModel?.errorMessage = nil } }
            )) {
                Button("OK") { viewModel?.errorMessage = nil }
            } message: {
                Text(viewModel?.errorMessage ?? "")
            }
        }
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { viewModel?.searchText ?? "" },
            set: { viewModel?.searchText = $0 }
        )
    }

    // MARK: - 列表内容（含四态）

    private func serverListContent(vm: ServerListViewModel) -> some View {
        List {
            Section { activeSessionBar(vm: vm) }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            Section { groupFilterBar(vm: vm) }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            Section { serverCards(vm: vm) }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if vm.filteredServers.isEmpty {
                emptyState(vm: vm)
            }
        }
    }

    /// 活跃会话悬浮返回条
    @ViewBuilder
    private func activeSessionBar(vm: ServerListViewModel) -> some View {
        if sessionManager.hasActiveSessions {
            Button {
                // 切回 Terminal Tab：通过 openTerminal 复用当前会话的服务器
                if let current = sessionManager.currentSession {
                    openTerminal(current.server)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "terminal.fill")
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Active Sessions")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("\(sessionManager.sessions.count) session(s) connected")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.white)
                }
                .padding(14)
                .background(palette.auroraGradient)
                .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
                .shadow(color: palette.brand.opacity(0.3), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
        }
    }

    /// 横向分组筛选胶囊条（含 + 新建）
    private func groupFilterBar(vm: ServerListViewModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                groupPill(title: "All", icon: "square.grid.2x2", isSelected: vm.selectedGroup == nil) {
                    vm.selectedGroup = nil
                }
                ForEach(vm.groups) { group in
                    groupPill(title: group.name, icon: group.icon, color: Color(hex: group.color),
                              isSelected: vm.selectedGroup?.id == group.id) {
                        vm.selectedGroup = group
                    }
                    .contextMenu {
                        Button("Edit") { groupSheetMode = .edit(group) }
                        Button("Delete", role: .destructive) { groupToDelete = group }
                    }
                }
                Button {
                    groupSheetMode = .add
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.brandAccent)
                        .frame(width: 34, height: 34)
                        .background(palette.card)
                        .clipShape(Capsule())
                        .overlay { Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.5) }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func groupPill(title: String, icon: String, color: Color? = nil, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            HapticManager.selection()
            action()
        }) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                Text(title)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(isSelected ? .white : (color ?? palette.secondaryText))
            .background(isSelected ? AnyShapeStyle(palette.auroraGradient) : AnyShapeStyle(palette.card))
            .clipShape(Capsule())
            .overlay { Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.5) }
        }
        .buttonStyle(.plain)
    }

    /// 精致服务器卡片列表
    @ViewBuilder
    private func serverCards(vm: ServerListViewModel) -> some View {
        if !vm.filteredServers.isEmpty {
            ForEach(vm.filteredServers) { server in
                ServerCard(
                    server: server,
                    sessionManager: sessionManager,
                    palette: palette,
                    healthStatus: healthViewModel?.status(for: server.id) ?? .notChecked,
                    onSelect: { HapticManager.selection(); openTerminal(server) },
                    onEdit: { sheetMode = .edit(server) },
                    onDelete: { serverToDelete = server; showDeleteConfirmation = true },
                    onCopySSH: { copySSHCommand(server) },
                    onBrowseFiles: { fileBrowserServer = server },
                    onPortForward: { portForwardServer = server },
                    onHealthCheck: { healthCheckServerID = server.id; showHealthCheck = true },
                    onMonitor: { monitorServer = server },
                    onServiceControl: { serviceControlServer = server },
                    onLogTailer: { logTailerServer = server }
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
    }

    private func emptyState(vm: ServerListViewModel) -> some View {
        ContentUnavailableView {
            Label(vm.searchText.isEmpty ? "No Servers" : "No Results",
                  systemImage: vm.searchText.isEmpty ? "server.rack" : "magnifyingglass")
        } description: {
            Text(vm.searchText.isEmpty ? "Add your first server to get started" : "No servers match your search")
        } actions: {
            if vm.searchText.isEmpty {
                Button("Add Server") { sheetMode = .add }
            }
        }
    }

    private func copySSHCommand(_ server: Server) {
        let cmd = "ssh \(server.username)@\(server.host) -p \(server.port)"
        UIPasteboard.general.string = cmd
        HapticManager.notification(.success)
    }
}

#Preview {
    ServerListView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, HealthCheckRule.self, PortForwardRule.self])
        .environment(\.terminalSessionManager, TerminalSessionManager())
}