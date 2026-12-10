import SwiftUI
import SwiftData

/// 自定义健康检查规则管理：全局预设 + 单机覆盖。
@MainActor
struct HealthCheckRuleEditorSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \HealthCheckRule.createdAt) private var rules: [HealthCheckRule]

    @State private var editingRule: HealthCheckRule?
    @State private var isAdding = false
    @State private var errorMessage: String?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        List {
            Section {
                if rules.isEmpty {
                    Text("No custom rules yet. Global rules apply to every server.")
                        .foregroundStyle(palette.secondaryText)
                }
                ForEach(rules) { rule in
                    Button {
                        editingRule = rule
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: rule.isEnabled ? "checkmark.seal.fill" : "seal")
                                .foregroundStyle(rule.isEnabled ? palette.connected : palette.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name.isEmpty ? rule.command : rule.name)
                                    .foregroundStyle(palette.primaryText)
                                Text(rule.command)
                                    .font(NexusTheme.mono(11))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(rule.kind.displayName)
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete(perform: delete)
            } header: {
                Text("Rules")
            } footer: {
                Text("Rules with a server override apply only to that server. Each rule has its own timeout.")
            }
        }
        .navigationTitle("Health Rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isAdding = true
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $isAdding) {
            NavigationStack {
                HealthCheckRuleForm(rule: nil) { saved in
                    modelContext.insert(saved)
                    persist()
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            NavigationStack {
                HealthCheckRuleForm(rule: rule) { saved in
                    rule.name = saved.name
                    rule.command = saved.command
                    rule.kind = saved.kind
                    rule.expectedValue = saved.expectedValue
                    rule.timeoutSeconds = saved.timeoutSeconds
                    rule.isEnabled = saved.isEnabled
                    persist()
                }
            }
        }
        .alert("Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func delete(at offsets: IndexSet) {
        let snapshot = offsets.map { rules[$0] }
        snapshot.forEach { modelContext.delete($0) }
        persist()
    }

    private func persist() {
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to save health check rule: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to save rule", comment: "Health rule save error")
        }
    }
}

/// 单条规则的编辑表单（独立文件内聚，避免主面板膨胀）。
@MainActor
struct HealthCheckRuleForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let rule: HealthCheckRule?
    let onSave: (HealthCheckRule) -> Void

    @State private var name: String = ""
    @State private var command: String = ""
    @State private var kind: HealthCheckRuleKind = .exitCode
    @State private var expectedValue: String = "0"
    @State private var timeoutSeconds: Double = 8
    @State private var isEnabled: Bool = true
    @State private var didLoad = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }
    private var formTitle: LocalizedStringKey {
        rule == nil ? "Add Rule" : "Edit Rule"
    }
    private var canSave: Bool {
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (kind == .exitCode || !expectedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        Form {
            Section("Rule") {
                TextField("Name", text: $name)
                Picker("Match", selection: $kind) {
                    ForEach(HealthCheckRuleKind.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                TextField(kind.placeholder, text: $expectedValue)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                Toggle("Enabled", isOn: $isEnabled)
            }

            Section("Command") {
                TextEditor(text: $command)
                    .font(NexusTheme.mono(12))
                    .frame(minHeight: 90)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(palette.surfaceCanvas)
                    .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.button))
            }

            Section {
                Stepper(value: $timeoutSeconds, in: 2...60, step: 1) {
                    Text(String(localized: "Timeout: \(Int(timeoutSeconds))s", comment: "Health rule timeout"))
                }
            } footer: {
                Text("The exit code, keyword or regular expression decides whether the check passes.")
            }
        }
        .navigationTitle(formTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!canSave)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let rule else { return }
        name = rule.name
        command = rule.command
        kind = rule.kind
        expectedValue = rule.expectedValue
        timeoutSeconds = rule.timeoutSeconds
        isEnabled = rule.isEnabled
    }

    private func save() {
        let target = rule ?? HealthCheckRule()
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        target.kind = kind
        target.expectedValue = expectedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        target.timeoutSeconds = timeoutSeconds
        target.isEnabled = isEnabled
        onSave(target)
        dismiss()
    }
}
