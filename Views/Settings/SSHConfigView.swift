import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// `~/.ssh/config` 导入与脱敏导出页面。
/// 仅解析非敏感连接元数据（Host / HostName / User / Port / ProxyJump），绝不读取私钥文件。
@MainActor
struct SSHConfigView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme

    @State private var parsedEntries: [SSHConfigEntry] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var showFileImporter = false
    @State private var showPasteSheet = false
    @State private var pastedText = ""
    @State private var exportData: Data?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        List {
            Section {
                Button {
                    showFileImporter = true
                } label: {
                    Label(String(localized: "Import Config File", comment: "Import ssh config file"), systemImage: "doc.badge.plus")
                }

                Button {
                    pastedText = ""
                    showPasteSheet = true
                } label: {
                    Label(String(localized: "Paste SSH Config", comment: "Paste ssh config text"), systemImage: "doc.on.clipboard")
                }

                Button {
                    prepareExport()
                } label: {
                    Label(String(localized: "Export SSH Config", comment: "Export ssh config file"), systemImage: "square.and.arrow.up")
                }
            } header: {
                Text(String(localized: "Actions", comment: "Actions header"))
            } footer: {
                Text(String(localized: "Private key files and passwords are never read or exported. Entries referencing IdentityFile should be bound in SSH Key Vault after import.", comment: "SSH config security note"))
            }

            if !parsedEntries.isEmpty {
                Section {
                    ForEach(parsedEntries) { entry in
                        Button {
                            toggleSelection(entry.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(entry.id) ? palette.brandAccent : palette.muted)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.alias)
                                        .font(.headline)
                                        .foregroundStyle(palette.primaryText)
                                    Text(entry.displayAddress)
                                        .font(NexusTheme.mono(11))
                                        .foregroundStyle(palette.secondaryText)
                                    if let jump = entry.proxyJump {
                                        Text(String(localized: "ProxyJump: \(jump)", comment: "SSH config jump host"))
                                            .font(.caption2)
                                            .foregroundStyle(palette.muted)
                                    }
                                    if entry.hasIdentityFile {
                                        Text(String(localized: "Key required in Key Vault", comment: "SSH config key hint"))
                                            .font(.caption2)
                                            .foregroundStyle(palette.connecting)
                                    }
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        importSelected()
                    } label: {
                        HStack {
                            Spacer()
                            Text(String(localized: "Import Selected (\(selectedIDs.count))", comment: "Import selected ssh config entries"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(selectedIDs.isEmpty)
                } header: {
                    Text(String(localized: "Preview (\(parsedEntries.count))", comment: "SSH config preview header"))
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage).foregroundStyle(palette.connected)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas.ignoresSafeArea())
        .navigationTitle(String(localized: "SSH Config", comment: "SSH Config navigation title"))
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data, .plainText]) { result in
            switch result {
            case .success(let url):
                loadConfigFile(from: url)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: Binding(
                get: { exportData != nil },
                set: { if !$0 { exportData = nil } }
            ),
            document: exportData.map { DataFileDocument(data: $0) },
            contentType: .plainText,
            defaultFilename: "ssh_config"
        ) { result in
            switch result {
            case .success:
                statusMessage = String(localized: "SSH config exported", comment: "SSH config export success")
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
            exportData = nil
        }
        .sheet(isPresented: $showPasteSheet) {
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $pastedText)
                        .font(NexusTheme.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(10)
                        .background(palette.card)
                }
                .navigationTitle(String(localized: "Paste SSH Config", comment: "Paste ssh config text"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(String(localized: "Cancel", comment: "Cancel button")) { showPasteSheet = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "Parse", comment: "Parse ssh config button")) {
                            applyParsed(SSHConfigService.parse(pastedText))
                            showPasteSheet = false
                        }
                        .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .alert(
            String(localized: "Error", comment: "Error title"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(String(localized: "OK", comment: "OK button")) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadConfigFile(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                errorMessage = String(localized: "Unable to read SSH config as text.", comment: "SSH config decode error")
                return
            }
            applyParsed(SSHConfigService.parse(text))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyParsed(_ entries: [SSHConfigEntry]) {
        parsedEntries = entries
        selectedIDs = Set(entries.map(\.id))
        statusMessage = entries.isEmpty
            ? String(localized: "No valid Host entries found.", comment: "SSH config empty result")
            : nil
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func importSelected() {
        let chosen = parsedEntries.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        do {
            let existing = try modelContext.fetch(FetchDescriptor<Server>())
            let summary = try SSHConfigService.importEntries(chosen, existingServers: existing, modelContext: modelContext)
            statusMessage = String(
                localized: "Imported \(summary.insertedCount) servers (\(summary.skippedCount) skipped, \(summary.linkedJumpCount) jump links).",
                comment: "SSH config import summary"
            )
            parsedEntries = []
            selectedIDs = []
        } catch {
            AppLogger.database.error("SSH config import failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func prepareExport() {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<Server>(sortBy: [SortDescriptor(\.createdAt)]))
            let text = SSHConfigService.export(servers: servers)
            exportData = Data(text.utf8)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
