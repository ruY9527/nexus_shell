import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct DataFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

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
                palette.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    pathBar
                    if let error = viewModel.errorMessage { errorBanner(error) }
                    fileList
                }
                if viewModel.isBusy {
                    Color.black.opacity(0.18).ignoresSafeArea()
                    ProgressView(viewModel.isConnecting ? "Connecting…" : "Working…")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                        .accessibilityLabel("New Folder")
                        .disabled(viewModel.isBusy || viewModel.isConnecting)
                    Button { showImporter = true } label: { Image(systemName: "arrow.up.doc") }
                        .accessibilityLabel("Upload File")
                        .disabled(viewModel.isBusy || viewModel.isConnecting)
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
            .alert(item: Binding(
                get: { viewModel.pendingHostKey.map { SFTPHostKeyAlert(decision: $0) } },
                set: { _ in viewModel.pendingHostKey = nil }
            )) { item in
                hostKeyAlert(item.decision)
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            Button { Task { await viewModel.goToParent() } } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(viewModel.currentPath == "/" || viewModel.currentPath == "~" || viewModel.isBusy)
            .accessibilityLabel("Parent Directory")
            Image(systemName: "folder.fill").foregroundStyle(NexusTheme.brand)
            Text(viewModel.currentPath)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(palette.cardBackground)
    }

    private var fileList: some View {
        List(viewModel.files) { item in
            Button {
                if item.isDirectory {
                    Task { await viewModel.open(item) }
                } else {
                    Task { await viewModel.download(item) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc")
                        .foregroundStyle(item.isDirectory ? NexusTheme.brand : palette.secondaryText)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).foregroundStyle(palette.primaryText)
                        if !item.isDirectory {
                            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Spacer()
                    Image(systemName: item.isDirectory ? "chevron.right" : "square.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, 4)
            }
            .accessibilityLabel(item.isDirectory ? "Open folder \(item.name)" : "Download \(item.name)")
            .listRowBackground(palette.cardBackground)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if viewModel.files.isEmpty && !viewModel.isBusy {
                ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("Upload a file or open another directory."))
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(NexusTheme.danger)
            Text(message).font(.caption).foregroundStyle(palette.primaryText)
            Spacer()
            Button("Retry") { Task { await viewModel.connect() } }.font(.caption.bold())
        }
        .padding()
        .background(NexusTheme.danger.opacity(0.1))
    }

    private func hostKeyAlert(_ decision: HostKeyDecision) -> Alert {
        switch decision {
        case .newHost(let host, let port, let fingerprint):
            return Alert(
                title: Text("New Host Key"),
                message: Text("First time connecting to \(host):\(port).\nFingerprint: \(fingerprint)\nTrust this host?"),
                primaryButton: .default(Text("Trust")) { Task { await viewModel.trustHostKeyAndReconnect() } },
                secondaryButton: .cancel { viewModel.rejectHostKey() }
            )
        case .changed(let host, let port, let previous, let current):
            return Alert(
                title: Text("Host Key Changed"),
                message: Text("WARNING: The host key for \(host):\(port) changed. This may indicate a man-in-the-middle attack.\nPrevious: \(previous)\nCurrent: \(current)\nDo you trust the new key?"),
                primaryButton: .destructive(Text("Trust New Key")) { Task { await viewModel.trustHostKeyAndReconnect() } },
                secondaryButton: .cancel { viewModel.rejectHostKey() }
            )
        }
    }
}

private struct SFTPHostKeyAlert: Identifiable {
    let decision: HostKeyDecision
    var id: String {
        switch decision {
        case .newHost(let host, let port, let fingerprint): "new-\(host)-\(port)-\(fingerprint)"
        case .changed(let host, let port, _, let fingerprint): "changed-\(host)-\(port)-\(fingerprint)"
        }
    }
}
