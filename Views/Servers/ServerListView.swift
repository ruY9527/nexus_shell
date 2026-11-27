import SwiftUI
import SwiftData

struct ServerListView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel: ServerListViewModel?
    @State private var sheetMode: ServerSheetMode?
    @State private var selectedServer: Server?
    @State private var showTerminal: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var serverToDelete: Server?

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    @Bindable var vm = viewModel
                    serverListContent(vm: viewModel, searchText: $vm.searchText)
                } else {
                    ProgressView("Loading...")
                }
            }
            .navigationTitle("Servers")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sheetMode = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $sheetMode) { mode in
                NavigationStack {
                    ServerEditView(server: mode.server, modelContext: modelContext) { _ in
                        // applyChanges 已就地保存（新增也已 insert），这里只需刷新列表。
                        viewModel?.loadServers()
                    }
                }
            }
            .navigationDestination(isPresented: $showTerminal) {
                if let selectedServer {
                    TerminalView(server: selectedServer)
                }
            }
            .confirmationDialog("Delete Server?", isPresented: $showDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    if let server = serverToDelete {
                        viewModel?.deleteServer(server)
                    }
                }
            } message: {
                Text("Are you sure you want to delete this server? This action cannot be undone.")
            }
            .onAppear {
                if viewModel == nil {
                    viewModel = ServerListViewModel(modelContext: modelContext)
                    viewModel?.loadServers()
                } else {
                    // 从终端/编辑页返回时重新拉取，立即反映 lastConnected 与排序变化
                    viewModel?.loadServers()
                }
            }
            // SwiftData 任意保存（连接成功更新 lastConnected、编辑保存等）后自动刷新列表，
            // 保证回到列表即看到最新连接时间与排序。
            .onReceive(NotificationCenter.default.publisher(for: .nexusShellDataDidSave)) { _ in
                viewModel?.loadServers()
            }
        }
    }

    @ViewBuilder
    private func serverListContent(vm: ServerListViewModel, searchText: Binding<String>) -> some View {
        if vm.servers.isEmpty && vm.searchText.isEmpty {
            ContentUnavailableView {
                Label("No Servers", systemImage: "server.rack")
            } description: {
                Text("Add your first server to get started")
            } actions: {
                Button("Add Server") { sheetMode = .add }
            }
        } else {
            List {
                if vm.searchText.isEmpty {
                    groupsSection(vm: vm)
                }
                allServersSection(vm: vm)
            }
            .searchable(text: searchText, prompt: "Search servers...")
            .overlay {
                if vm.filteredServers.isEmpty && !vm.searchText.isEmpty {
                    ContentUnavailableView.search(text: vm.searchText)
                }
            }
        }
    }

    @ViewBuilder
    private func groupsSection(vm: ServerListViewModel) -> some View {
        Section("Groups") {
            ForEach(vm.groups) { group in
                NavigationLink {
                    ServerListFilteredView(
                        viewModel: vm,
                        group: group,
                        selectedServer: $selectedServer,
                        showTerminal: $showTerminal
                    )
                } label: {
                    HStack {
                        Image(systemName: group.icon)
                            .foregroundStyle(Color(hex: group.color))
                        Text(group.name)
                        Spacer()
                        Text("\(vm.serverCount(for: group))")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func allServersSection(vm: ServerListViewModel) -> some View {
        Section("All Servers") {
            ForEach(vm.filteredServers) { server in
                ServerListRow(
                    server: server,
                    onSelect: {
                        selectedServer = server
                        showTerminal = true
                    },
                    onEdit: {
                        sheetMode = .edit(server)
                    },
                    onDelete: {
                        serverToDelete = server
                        showDeleteConfirmation = true
                    }
                )
            }
        }
    }
}

/// 区分新增 / 编辑，避免 `showAddServer + selectedServer` 双状态不同步导致编辑态复用残留。
enum ServerSheetMode: Identifiable {
    case add
    case edit(Server)

    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let server): return "edit-\(server.id.uuidString)"
        }
    }

    var server: Server? {
        switch self {
        case .add: return nil
        case .edit(let server): return server
        }
    }
}

struct ServerRowView: View {
    let server: Server

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(hex: server.color))
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: "server.rack")
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(server.name)
                    .font(.headline)

                Text(server.displayAddress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let lastConnected = server.lastConnected {
                Text(lastConnected.relativeFormatted)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ServerListRow: View {
    let server: Server
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ServerRowView(server: server)
            .contentShape(Rectangle())
            .onTapGesture {
                HapticManager.selection()
                onSelect()
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
            .swipeActions(edge: .leading) {
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.blue)
            }
    }
}

struct ServerListFilteredView: View {
    let viewModel: ServerListViewModel
    let group: ServerGroup
    @Binding var selectedServer: Server?
    @Binding var showTerminal: Bool

    var body: some View {
        List {
            ForEach(viewModel.servers.filter { $0.groupId == group.id }) { server in
                ServerRowView(server: server)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedServer = server
                        showTerminal = true
                    }
            }
        }
        .navigationTitle(group.name)
    }
}

#Preview {
    ServerListView()
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self])
}
