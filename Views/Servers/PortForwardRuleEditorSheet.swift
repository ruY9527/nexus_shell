import SwiftUI
import SwiftData

/// 端口转发规则编辑表单（独立二级页面，避免主页面膨胀）。
@MainActor
struct PortForwardRuleEditorSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let rule: PortForwardRule?
    let serverID: UUID
    let onSave: () -> Void

    @State private var name: String = ""
    @State private var direction: PortForwardDirection = .local
    @State private var bindHost: String = "127.0.0.1"
    @State private var bindPort: String = "8080"
    @State private var targetHost: String = "127.0.0.1"
    @State private var targetPort: String = "80"
    @State private var autoStart: Bool = false
    @State private var didLoad = false
    @State private var errorMessage: String?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var bindPortValue: Int { Int(bindPort) ?? 0 }
    private var targetPortValue: Int { Int(targetPort) ?? 0 }
    private var canSave: Bool {
        !targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (1...65535).contains(bindPortValue)
            && (1...65535).contains(targetPortValue)
            && !(direction == .remote && bindHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        Form {
            Section("Tunnel") {
                TextField("Name", text: $name)
                Picker("Direction", selection: $direction) {
                    ForEach(PortForwardDirection.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                Toggle("Start with session", isOn: $autoStart)
            }

            Section {
                if direction == .remote {
                    TextField("Listen Address", text: $bindHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                HStack {
                    Text(direction == .local ? LocalizedStringKey("Local Port") : LocalizedStringKey("Remote Port"))
                    Spacer()
                    TextField("8080", text: $bindPort)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
            } header: {
                Text("Listen")
            } footer: {
                Text(direction == .local
                     ? LocalizedStringKey("Local tunnels always bind to 127.0.0.1 of this device.")
                     : LocalizedStringKey("The SSH server listens on this address and forwards traffic back to this device."))
            }

            Section("Target") {
                TextField("Target Host", text: $targetHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                HStack {
                    Text("Target Port")
                    Spacer()
                    TextField("80", text: $targetPort)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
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
        .alert("Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear(perform: load)
    }

    private var formTitle: LocalizedStringKey {
        rule == nil ? "Add Tunnel" : "Edit Tunnel"
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let rule else {
            bindHost = "127.0.0.1"
            return
        }
        name = rule.name
        direction = rule.direction
        bindHost = rule.bindHost
        bindPort = String(rule.bindPort)
        targetHost = rule.targetHost
        targetPort = String(rule.targetPort)
        autoStart = rule.autoStart
    }

    private func save() {
        let target = rule ?? PortForwardRule(serverId: serverID)
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.direction = direction
        target.bindHost = direction == .local ? "127.0.0.1" : bindHost.trimmingCharacters(in: .whitespaces)
        target.bindPort = bindPortValue
        target.targetHost = targetHost.trimmingCharacters(in: .whitespaces)
        target.targetPort = targetPortValue
        target.autoStart = autoStart

        if let message = target.validationError() {
            errorMessage = message
            return
        }
        if rule == nil { modelContext.insert(target) }
        do {
            try modelContext.save()
            onSave()
            dismiss()
        } catch {
            AppLogger.database.error("Failed to save port forward rule: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to save port forwarding rule", comment: "Port forward save error")
        }
    }
}
