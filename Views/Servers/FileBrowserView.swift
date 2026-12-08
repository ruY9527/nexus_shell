import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor
struct FileBrowserView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: FileBrowserViewModel
    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    init(server: Server) {
        _viewModel = State(initialValue: FileBrowserViewModel(server: server))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.surfaceCanvas.ignoresSafeArea()
                VStack(spacing: 0) {
                    pathBar
                    if let error = viewModel.errorMessage { errorBanner(error) }
                    if viewModel.isTransferring { transferBar }
                    fileList
                }
                if viewModel.isConnecting { busyOverlay(String(localized: "Connecting…")) }
            }
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                        .accessibilityLabel("New Folder")
                        .disabled(viewModel.isBusy)
                    Button { showImporter = true } label: { Image(systemName: "arrow.up.doc") }
                        .accessibilityLabel("Upload File")
                        .disabled(viewModel.isBusy)
                    Button { Task { await viewModel.loadDirectory(at: viewModel.currentPath) } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Files")
                    .disabled(viewModel.isBusy)
                }
            }
            .task {
                viewModel.configure(modelContext: modelContext)
                await viewModel.connect()
            }
            .onDisappear { Task { await viewModel.disconnect() } }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url): Task { await viewModel.upload(from: url) }
                case .failure(let error): viewModel.errorMessage = error.localizedDescription
                }
            }
            .fileExporter(
                isPresented: Binding(
                    get: { viewModel.exportData != nil },
                    set: { if !$0 { viewModel.exportData = nil } }
                ),
                document: viewModel.exportData.map { DataFileDocument(data: $0) },
                contentType: .data,
                defaultFilename: viewModel.exportFilename
            ) { result in
                if case .failure(let error) = result { viewModel.errorMessage = error.localizedDescription }
                viewModel.exportData = nil
            }
            .alert("New Folder", isPresented: $showNewFolder) {
                TextField("Folder Name", text: $newFolderName)
                Button("Create") {
                    let name = newFolderName
                    newFolderName = ""
                    Task { await viewModel.createDirectory(named: name) }
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
            .alert("Rename or Move", isPresented: Binding(
                get: { viewModel.renameItem != nil },
                set: { if !$0 { viewModel.renameItem = nil } }
            )) {
                TextField("New Name or Path", text: $viewModel.renameText)
                Button("Save") { Task { await viewModel.confirmRename() } }
                Button("Cancel", role: .cancel) { viewModel.renameItem = nil }
            }
            .confirmationDialog(
                "Delete File?",
                isPresented: Binding(
                    get: { viewModel.deleteCandidate != nil },
                    set: { if !$0 { viewModel.deleteCandidate = nil } }
                ),
                presenting: viewModel.deleteCandidate
            ) { item in
                Button("Delete", role: .destructive) { Task { await viewModel.confirmDelete() } }
            } message: { item in
                Text(item.isDirectory
                     ? String(localized: "The directory must be empty. This cannot be undone.")
                     : String(localized: "This cannot be undone."))
            }
            .sheet(item: Binding(
                get: { viewModel.detailItem },
                set: { if $0 == nil { viewModel.detailItem = nil } }
            )) { item in
                RemoteFileDetailSheet(viewModel: viewModel, item: item)
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: Binding(
                get: { viewModel.editorItem },
                set: { if $0 == nil { viewModel.editorItem = nil } }
            )) { item in
                RemoteTextEditorSheet(viewModel: viewModel, item: item)
                    .presentationDetents([.large])
            }
            .hostKeyConfirmation(
                decision: viewModel.pendingHostKey,
                onTrust: { decision in Task { await viewModel.trustHostKeyAndReconnect(decision) } },
                onReject: { viewModel.rejectHostKey() },
                onDismiss: { viewModel.pendingHostKey = nil }
            )
        }
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            Button { Task { await viewModel.goToParent() } } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(viewModel.currentPath == "/" || viewModel.currentPath == "~" || viewModel.isBusy)
            .accessibilityLabel("Parent Directory")
            Image(systemName: "folder.fill").foregroundStyle(palette.brand)
            Text(viewModel.currentPath)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(palette.card)
    }

    private var transferBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(viewModel.transferDescription ?? String(localized: "Transferring…"))
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text("\(Int((viewModel.transferProgress ?? 0) * 100))%")
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.secondaryText)
                Button("Cancel") { viewModel.cancelTransfer() }
                    .font(.caption)
            }
            ProgressView(value: viewModel.transferProgress ?? 0)
                .tint(palette.brand)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(palette.elevated)
    }

    private var fileList: some View {
        List(viewModel.files) { item in
            FileBrowserRow(
                item: item,
                palette: palette,
                onOpen: { Task {
                    if item.isDirectory { await viewModel.open(item) } else { await viewModel.download(item) }
                } },
                onDetails: { Task { await viewModel.showDetails(item) } },
                onEdit: { Task { await viewModel.openTextEditor(item) } },
                onRename: { viewModel.requestRename(item) },
                onDelete: { viewModel.deleteCandidate = item }
            )
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if viewModel.files.isEmpty && !viewModel.isBusy {
                ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("Upload a file or open another directory."))
            }
        }
    }

    private func busyOverlay(_ message: String) -> some View {
        Color.black.opacity(0.18).ignoresSafeArea()
            .overlay {
                ProgressView(message)
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.error)
            Text(message).font(.caption).foregroundStyle(palette.primaryText)
            Spacer()
            Button("Retry") { Task { await viewModel.connect() } }.font(.caption.bold())
        }
        .padding()
        .background(palette.error.opacity(0.1))
    }
}
