import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor
struct ServerEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \ServerGroup.sortOrder) private var groups: [ServerGroup]
    @Query(sort: \SSHKey.name) private var sshKeys: [SSHKey]
    @Query(sort: \Server.name) private var allServers: [Server]
    @State private var viewModel: ServerEditViewModel
    @State private var showPassword: Bool = false
    @State private var newTag: String = ""
    @State private var showSaveError: Bool = false
    @State private var showKeyImporter: Bool = false

    let onSave: (Server) -> Void

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }
    private var canSave: Bool {
        viewModel.isValid
            && (viewModel.authMethod == .password || viewModel.selectedSSHKeyID != nil || !viewModel.privateKey.isEmpty || viewModel.hasLegacyPrivateKey)
            && viewModel.jumpHostValidationError(candidates: allServers) == nil
    }

    /// 跳板机候选：排除自身，并预先剔除会形成 A → B → A 环路的服务器。
    private var jumpHostCandidates: [Server] {
        let nodes = allServers.map(\.jumpNode)
        return allServers.filter { candidate in
            guard candidate.id != viewModel.serverID else { return false }
            do {
                try JumpHostResolver.validateAssignment(
                    serverID: viewModel.serverID,
                    candidateJumpID: candidate.id,
                    nodes: nodes
                )
                return true
            } catch {
                return false
            }
        }
    }
    private let presetColors = ["#007AFF", "#34C759", "#FF3B30", "#FF9500", "#AF52DE", "#5AC8FA", "#FF2D55", "#8E8E93"]

    /// 由父视图显式传入 modelContext，确保 ViewModel 在 init 时就持有正确的托管上下文。
    /// ViewModel 为 @MainActor，init 也须在 MainActor 上调用。
    @MainActor
    init(server: Server? = nil, modelContext: ModelContext, onSave: @escaping (Server) -> Void) {
        self.onSave = onSave
        _viewModel = State(initialValue: ServerEditViewModel(server: server, modelContext: modelContext))
    }

    var body: some View {
        Form {
            previewCard

            Section("Connection") {
                TextField("Name", text: $viewModel.name)
                HStack {
                    Text("Host").foregroundStyle(palette.secondaryText)
                    Spacer()
                    TextField("example.com", text: $viewModel.host)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("Port").foregroundStyle(palette.secondaryText)
                    Spacer()
                    TextField("22", text: $viewModel.port)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                TextField("Username", text: $viewModel.username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }

            Section("Authentication") {
                Picker("Method", selection: $viewModel.authMethod) {
                    ForEach(Server.AuthMethod.allCases, id: \.self) { method in
                        Text(method == .password ? "Password" : "Private Key").tag(method)
                    }
                }
                .pickerStyle(.segmented)

                if viewModel.authMethod == .password {
                    HStack {
                        if showPassword {
                            TextField("Password", text: $viewModel.password)
                        } else {
                            SecureField("Password", text: $viewModel.password)
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if viewModel.isEditing {
                        Text("Leave empty to keep the stored password")
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                } else {
                    Picker("Key Source", selection: $viewModel.selectedSSHKeyID) {
                        Text("Server-specific Key").tag(nil as UUID?)
                        ForEach(sshKeys) { key in
                            Text(key.name).tag(key.id as UUID?)
                        }
                    }

                    if viewModel.selectedSSHKeyID != nil {
                        Label("This server uses a key from SSH Key Vault. Its contents stay hidden.", systemImage: "key.fill")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            TextEditor(text: $viewModel.privateKey)
                                .frame(minHeight: 110)
                                .font(NexusTheme.mono(11))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .scrollContentBackground(.hidden)
                                .padding(8)
                                .background(palette.surfaceCanvas)
                                .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.button))
                                .overlay {
                                    RoundedRectangle(cornerRadius: NexusTheme.Radius.button)
                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
                                }

                            Button {
                                showKeyImporter = true
                            } label: {
                                Label("Import Private Key", systemImage: "folder.badge.plus")
                                    .font(.subheadline)
                            }
                            .fileImporter(isPresented: $showKeyImporter, allowedContentTypes: [.plainText, .data]) { result in
                                switch result {
                                case .success(let url):
                                    guard url.startAccessingSecurityScopedResource() else { return }
                                    defer { url.stopAccessingSecurityScopedResource() }
                                    do {
                                        viewModel.privateKey = try String(contentsOf: url, encoding: .utf8)
                                    } catch {
                                        AppLogger.ui.error("Failed to import private key: \(error.localizedDescription)")
                                        viewModel.errorMessage = error.localizedDescription
                                        showSaveError = true
                                    }
                                case .failure(let error):
                                    AppLogger.ui.error("Private key import failed: \(error.localizedDescription)")
                                }
                            }

                            SecureField("Passphrase (optional)", text: $viewModel.passphrase)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                            if viewModel.isEditing {
                                Text("Leave empty to keep the stored passphrase")
                                    .font(.caption2)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                    }
                }
            }

            ServerJumpHostSection(
                selection: $viewModel.selectedJumpHostId,
                candidates: jumpHostCandidates,
                validationMessage: viewModel.jumpHostValidationError(candidates: allServers)
            )

            Section("Organization") {
                Picker("Group", selection: $viewModel.selectedGroupId) {
                    Text("None").tag(nil as UUID?)
                    ForEach(groups) { group in
                        Label(group.name, systemImage: group.icon).tag(group.id as UUID?)
                    }
                }
            }

            Section("Tags") {
                ForEach(viewModel.tags, id: \.self) { tag in
                    HStack {
                        NXTagCapsule(text: tag)
                        Spacer()
                        Button {
                            viewModel.removeTag(tag)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    TextField("Add tag", text: $newTag)
                    Button("Add") {
                        viewModel.addTag(newTag)
                        newTag = ""
                    }
                    .disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section("Appearance") {
                HStack(spacing: 10) {
                    ForEach(presetColors, id: \.self) { c in
                        Circle()
                            .fill(Color(hex: c))
                            .frame(width: 26, height: 26)
                            .overlay {
                                if viewModel.color.lowercased() == c.lowercased() {
                                    Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                }
                            }
                            .onTapGesture { viewModel.color = c }
                    }
                    ColorPicker("", selection: Binding(
                        get: { Color(hex: viewModel.color) },
                        set: { viewModel.color = $0.hexString }
                    ))
                    .labelsHidden()
                    .frame(width: 26, height: 26)
                }
                TextField("Notes", text: $viewModel.notes, axis: .vertical)
                    .lineLimit(3...6)
            }

            Section {
                HStack {
                    Button {
                        Task { await viewModel.testConnection(allServers: allServers) }
                    } label: {
                        HStack {
                            if viewModel.isTesting { ProgressView().scaleEffect(0.8) }
                            Text("Test Connection")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(!canSave || viewModel.isTesting)
                }

                if let result = viewModel.testResult {
                    testBanner(result)
                }
            }
        }
        .navigationTitle(viewModel.isEditing ? "Edit Server" : "Add Server")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Error", isPresented: $showSaveError) {
            Button("OK") { showSaveError = false }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!canSave)
            }
        }
    }

    /// 顶部实时预览卡
    private var previewCard: some View {
        HStack(spacing: 14) {
            NXServerAvatar(name: viewModel.name.isEmpty ? "?" : viewModel.name,
                           color: Color(hex: viewModel.color), systemImage: "server.rack")
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.name.isEmpty ? "New Server" : viewModel.name)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Text("\(viewModel.username.isEmpty ? "user" : viewModel.username)@\(viewModel.host.isEmpty ? "host" : viewModel.host):\(viewModel.port)")
                    .font(NexusTheme.mono(12))
                    .foregroundStyle(palette.secondaryText)
                HStack(spacing: 5) {
                    Image(systemName: viewModel.authMethod == .privateKey ? "key.fill" : "lock.fill")
                        .font(.caption2)
                    Text(viewModel.authMethod == .privateKey ? "Private Key" : "Password")
                        .font(.caption2)
                }
                .foregroundStyle(palette.muted)
            }
            Spacer()
        }
        .padding(14)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card).strokeBorder(palette.borderSubtle, lineWidth: 0.5)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func testBanner(_ result: ServerEditViewModel.TestResult) -> some View {
        switch result {
        case .success(let message):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                Text(message).font(.caption)
            }
            .foregroundStyle(palette.connected)
            .padding(10)
            .background(palette.connected.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.button))
        case .failure(let message):
            HStack(spacing: 8) {
                Image(systemName: "xmark.circle.fill")
                Text(message).font(.caption)
            }
            .foregroundStyle(palette.error)
            .padding(10)
            .background(palette.error.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.button))
        }
    }

    /// 就地更新托管对象 + 保存凭据；任一失败都留在编辑页并展示错误，绝不 dismiss。
    private func save() {
        do {
            let server = try viewModel.applyChanges()
            do {
                try viewModel.saveCredentials(for: server.id)
            } catch {
                viewModel.errorMessage = error.localizedDescription
                showSaveError = true
                return
            }
            onSave(server)
            dismiss()
        } catch {
            showSaveError = true
        }
    }
}

#Preview {
    ServerEditPreview()
}

private struct ServerEditPreview: View {
    @Environment(\.modelContext) private var modelContext
    var body: some View {
        NavigationStack {
            ServerEditView(modelContext: modelContext) { _ in }
        }
        .modelContainer(for: [Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self, SSHKey.self, HealthCheckRule.self, PortForwardRule.self], inMemory: true)
    }
}
