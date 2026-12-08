import SwiftUI

/// App 内生成 Ed25519 密钥；可选 passphrase 仅作为独立 Keychain 项保存。
@MainActor
struct KeyGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: KeyVaultViewModel
    @State private var name = ""
    @State private var passphrase = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Key Details") {
                    TextField("Key Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    SecureField("Passphrase (optional)", text: $passphrase)
                }
                Section {
                    Text("Generated keys use unencrypted OpenSSH Ed25519 for Citadel compatibility. A passphrase is stored as a separate Keychain item and is not used to encrypt the private key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Generate SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate") {
                        viewModel.generateKey(name: name, passphrase: passphrase)
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isGenerating)
                }
            }
            .onChange(of: viewModel.didGenerateKey) { _, generated in
                if generated {
                    viewModel.didGenerateKey = false
                    dismiss()
                }
            }
        }
    }
}
