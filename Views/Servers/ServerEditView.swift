import SwiftUI
import SwiftData

struct ServerEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: ServerEditViewModel
    @State private var showPassword: Bool = false
    @State private var newTag: String = ""
    @State private var showSaveError: Bool = false

    let onSave: (Server) -> Void

    /// 由父视图显式传入 modelContext，确保 ViewModel 在 init 时就持有正确的托管上下文。
    /// ViewModel 为 @MainActor，init 也须在 MainActor 上调用。
    @MainActor
    init(server: Server? = nil, modelContext: ModelContext, onSave: @escaping (Server) -> Void) {
        self.onSave = onSave
        _viewModel = State(initialValue: ServerEditViewModel(server: server, modelContext: modelContext))
    }

    var body: some View {
        Form {
            Section("Server Information") {
                TextField("Name", text: $viewModel.name)
                TextField("Host", text: $viewModel.host)
                    .textContentType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)

                HStack {
                    Text("Port")
                    Spacer()
                    TextField("22", text: $viewModel.port)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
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
                } else {
                    VStack(alignment: .leading) {
                        Text("Private Key")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $viewModel.privateKey)
                            .frame(minHeight: 100)
                            .font(.system(.caption, design: .monospaced))
                            // 禁止智能引号 / 自动大写 / 自动纠正，避免破坏 PEM 内容
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                }
            }

            Section("Connection") {
                TextField("Username", text: $viewModel.username)
                    .textContentType(.username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            Section("Tags") {
                ForEach(viewModel.tags, id: \.self) { tag in
                    HStack {
                        Text(tag)
                        Spacer()
                        Button {
                            viewModel.removeTag(tag)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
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

            Section("Notes") {
                TextEditor(text: $viewModel.notes)
                    .frame(minHeight: 60)
            }

            Section("Color") {
                ColorPicker("Server Color", selection: Binding(
                    get: { Color(hex: viewModel.color) },
                    set: { viewModel.color = $0.hexString }
                ))
            }

            Section {
                Button {
                    Task { await viewModel.testConnection() }
                } label: {
                    HStack {
                        if viewModel.isTesting {
                            ProgressView()
                                .scaleEffect(0.8)
                        }
                        Text("Test Connection")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(!viewModel.isValid || viewModel.isTesting)

                if let result = viewModel.testResult {
                    switch result {
                    case .success(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    case .failure(let message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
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
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(!viewModel.isValid)
            }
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
    }
}
