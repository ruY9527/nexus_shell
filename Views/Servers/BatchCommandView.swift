import SwiftUI
import SwiftData

@MainActor
struct BatchCommandView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \ServerGroup.sortOrder) private var groups: [ServerGroup]
    let servers: [Server]

    @State private var viewModel: BatchCommandViewModel?
    /// 含占位符的预设先走参数面板
    @State private var snippetRequest: SnippetRequest?
    /// 破坏性预设的二次确认
    @State private var pendingPreset: BatchCommandPreset?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    /// 有结果时才提供报告导出（`ShareLink` 分享脱敏后的 Markdown 文本）。
    @ViewBuilder
    private var shareButton: some View {
        if let viewModel, !viewModel.results.isEmpty {
            ShareLink(item: viewModel.markdownReport()) {
                Label("Export Report", systemImage: "square.and.arrow.up")
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    content(viewModel)
                } else {
                    ProgressView("Loading...")
                }
            }
            .navigationTitle("Batch Command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    shareButton
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { snippetRequest != nil },
                set: { if !$0 { snippetRequest = nil } }
            )) {
                if let request = snippetRequest {
                    SnippetParameterSheet(
                        snippetName: request.name,
                        template: request.template,
                        onInsert: { text in
                            viewModel?.command = text
                            snippetRequest = nil
                        },
                        onRun: { text in
                            viewModel?.command = text
                            snippetRequest = nil
                            if let viewModel { Task { await viewModel.run(servers: servers) } }
                        }
                    )
                }
            }
            .confirmationDialog(
                "Run Destructive Command",
                isPresented: Binding(
                    get: { pendingPreset != nil },
                    set: { if !$0 { pendingPreset = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingPreset
            ) { preset in
                Button("Run") {
                    viewModel?.command = preset.command
                    pendingPreset = nil
                }
                Button("Cancel", role: .cancel) { pendingPreset = nil }
            } message: { _ in
                Text("This preset changes services on every selected server.")
            }
            .alert("Error", isPresented: Binding(
                get: { viewModel?.errorMessage != nil },
                set: { if !$0 { viewModel?.errorMessage = nil } }
            )) {
                Button("OK") { viewModel?.errorMessage = nil }
            } message: {
                Text(viewModel?.errorMessage ?? "")
            }
            .onAppear {
                if viewModel == nil { viewModel = BatchCommandViewModel(modelContext: modelContext) }
            }
        }
    }

    @ViewBuilder
    private func content(_ viewModel: BatchCommandViewModel) -> some View {
        List {
            Section {
                ForEach(servers) { server in
                    targetRow(server, viewModel: viewModel)
                }
            } header: {
                HStack {
                    Text("Target Servers")
                    Spacer()
                    selectionMenu(viewModel)
                }
            } footer: {
                Text("\(viewModel.selectedServerIDs.count) of \(servers.count) selected")
            }

            Section {
                TextEditor(text: Binding(get: { viewModel.command }, set: { viewModel.command = $0 }))
                    .font(NexusTheme.mono(13))
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(String(localized: "Command to run on all selected servers"))
            } header: {
                HStack {
                    Text("Command")
                    Spacer()
                    presetsMenu(viewModel)
                }
            } footer: {
                Text("Runs concurrently on at most 5 servers. Host keys must already be trusted.")
            }

            Section {
                Button {
                    Task { await viewModel.run(servers: servers) }
                } label: {
                    HStack {
                        if viewModel.isRunning { ProgressView() }
                        Label(
                            viewModel.isRunning
                                ? String(localized: "Running...")
                                : String(localized: "Run Batch Command"),
                            systemImage: "play.fill"
                        )
                    }
                }
                .disabled(
                    viewModel.isRunning
                        || viewModel.selectedServerIDs.isEmpty
                        || viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            BatchCommandResultsSection(viewModel: viewModel)
        }
    }

    private func targetRow(_ server: Server, viewModel: BatchCommandViewModel) -> some View {
        let isSelected = viewModel.selectedServerIDs.contains(server.id)
        return Button {
            viewModel.toggle(server)
        } label: {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? palette.connected : palette.muted)
                VStack(alignment: .leading) {
                    Text(server.name).foregroundStyle(palette.primaryText)
                    Text(server.displayAddress).font(.caption).foregroundStyle(palette.secondaryText)
                }
            }
        }
        .accessibilityLabel(server.name)
        .accessibilityValue(isSelected ? String(localized: "Selected") : String(localized: "Not selected"))
    }

    // MARK: - 按分组 / 标签一键勾选

    private func selectionMenu(_ viewModel: BatchCommandViewModel) -> some View {
        Menu {
            Button {
                viewModel.selectAll(servers)
            } label: {
                Label("Select All", systemImage: "checkmark.circle")
            }
            Button {
                viewModel.deselectAll()
            } label: {
                Label("Deselect All", systemImage: "circle")
            }

            if !groups.isEmpty {
                Menu {
                    ForEach(groups) { group in
                        Button(group.name) { viewModel.toggle(groupID: group.id, servers: servers) }
                    }
                    Button(String(localized: "Ungrouped")) { viewModel.toggle(groupID: nil, servers: servers) }
                } label: {
                    Label("By Group", systemImage: "folder")
                }
            }

            let tags = viewModel.availableTags(servers)
            if !tags.isEmpty {
                Menu {
                    ForEach(tags, id: \.self) { tag in
                        Button(tag) { viewModel.toggle(tag: tag, servers: servers) }
                    }
                } label: {
                    Label("By Tag", systemImage: "tag")
                }
            }
        } label: {
            Image(systemName: "checklist")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.brandAccent)
        }
        .accessibilityLabel(String(localized: "Selection options"))
    }

    // MARK: - 批量预设

    private func presetsMenu(_ viewModel: BatchCommandViewModel) -> some View {
        Menu {
            ForEach(BatchCommandPreset.all) { preset in
                Button {
                    apply(preset, viewModel: viewModel)
                } label: {
                    Label(preset.localizedTitle, systemImage: preset.systemImage)
                }
            }
        } label: {
            Image(systemName: "bolt.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.brandAccent)
        }
        .accessibilityLabel(String(localized: "Command presets"))
    }

    private func apply(_ preset: BatchCommandPreset, viewModel: BatchCommandViewModel) {
        if preset.takesParameters {
            snippetRequest = SnippetRequest(id: UUID(), name: preset.localizedTitle, template: preset.command)
        } else if preset.needsConfirmation {
            pendingPreset = preset
        } else {
            viewModel.command = preset.command
        }
    }
}
