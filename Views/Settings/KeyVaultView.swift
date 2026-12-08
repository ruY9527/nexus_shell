import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor
struct KeyVaultView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: KeyVaultViewModel?
    @State private var showImporter = false
    @State private var showGenerator = false
    @State private var selectedKey: SSHKey?
    @State private var keyToDelete: SSHKey?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    List(viewModel.keys) { key in
                        HStack(spacing: 0) {
                            Button { selectedKey = key } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "key.fill")
                                        .foregroundStyle(palette.brandAccent)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(key.name).font(.body.weight(.semibold))
                                        Text(key.createdAt, style: .date)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    Spacer()
                                    let count = viewModel.referenceCount(for: key)
                                    Text(String(localized: "\(count) server(s)"))
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "SSH key \(key.name)"))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { keyToDelete = key } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .overlay {
                        if viewModel.keys.isEmpty {
                            ContentUnavailableView("No SSH keys", systemImage: "key", description: Text("Import a private key or generate a new one."))
                        }
                    }
                    .overlay(alignment: .top) {
                        if let error = viewModel.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.white)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.error.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                                .padding()
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle("SSH Key Vault")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showImporter = true } label: {
                            Label("Import SSH Key", systemImage: "doc.badge.plus")
                        }
                        Button { showGenerator = true } label: {
                            Label("Generate SSH Key", systemImage: "key.viewfinder")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                ImportSSHKeyView(viewModel: viewModel)
            }
            .sheet(isPresented: $showGenerator) {
                if let viewModel {
                    KeyGeneratorSheet(viewModel: viewModel)
                }
            }
            .sheet(item: Binding(
                get: { selectedKey },
                set: { if $0 == nil { selectedKey = nil } }
            )) { key in
                if let viewModel {
                    KeyDetailView(viewModel: viewModel, key: key)
                }
            }
            .confirmationDialog("Delete SSH Key?", isPresented: Binding(
                get: { keyToDelete != nil },
                set: { if !$0 { keyToDelete = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let keyToDelete { viewModel?.deleteKey(keyToDelete) }
                    keyToDelete = nil
                }
            } message: {
                Text("The private key and its passphrase will be removed from Keychain.")
            }
            .onAppear {
                if viewModel == nil { viewModel = KeyVaultViewModel(modelContext: modelContext) }
                viewModel?.loadKeys()
            }
        }
    }
}

@MainActor
private struct ImportSSHKeyView: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: KeyVaultViewModel?
    @State private var name = ""
    @State private var passphrase = ""
    @State private var selectedURL: URL?
    @State private var showFileImporter = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Key Details") {
                    TextField("Key Name", text: $name)
                    SecureField("Passphrase (optional)", text: $passphrase)
                    Button {
                        showFileImporter = true
                    } label: {
                        Label(selectedURL?.lastPathComponent ?? String(localized: "Choose Private Key File"), systemImage: "doc.badge.plus")
                    }
                }
                if let error = localError ?? viewModel?.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Section {
                    Text("Private keys and passphrases are stored only in Keychain and are never shown again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Import SSH Key")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { importKey() }
                        .disabled((viewModel?.isImporting ?? true) || selectedURL == nil)
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data, .text]) { result in
                switch result {
                case .success(let url): selectedURL = url; localError = nil
                case .failure(let error): localError = error.localizedDescription
                }
            }
            .onChange(of: viewModel?.didImportKey) { _, imported in
                if imported == true { dismiss() }
            }
        }
    }

    private func importKey() {
        guard let selectedURL else { return }
        let accessing = selectedURL.startAccessingSecurityScopedResource()
        defer { if accessing { selectedURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: selectedURL)
            viewModel?.importKey(name: name, privateKey: data, passphrase: passphrase)
        } catch {
            AppLogger.keychain.error("Failed to read imported SSH key: \(error.localizedDescription)")
            localError = error.localizedDescription
        }
    }
}
