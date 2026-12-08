import SwiftUI
import UIKit

/// 密钥详情：公钥/指纹、重命名、已绑定服务器与一键部署。
@MainActor
struct KeyDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: KeyVaultViewModel
    let key: SSHKey

    @State private var publicKey = ""
    @State private var fingerprint = ""
    @State private var newName = ""
    @State private var showRename = false
    @State private var showCopyConfirmation = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }
    private var boundServers: [Server] { viewModel.servers(using: key) }

    var body: some View {
        NavigationStack {
            List {
                Section("Public Key") {
                    Text(publicKey.isEmpty ? String(localized: "This key has no readable public key.") : publicKey)
                        .font(NexusTheme.mono(10))
                        .textSelection(.enabled)
                        .lineLimit(6)
                    Button { copyPublicKey() } label: {
                        Label("Copy Public Key", systemImage: "doc.on.doc")
                    }
                    .disabled(publicKey.isEmpty)
                    ShareLink(item: publicKey) {
                        Label("Share Public Key", systemImage: "square.and.arrow.up")
                    }
                    .disabled(publicKey.isEmpty)
                }
                Section("Fingerprint") {
                    Text(fingerprint.isEmpty ? String(localized: "Unknown") : fingerprint)
                        .font(NexusTheme.mono(11))
                        .textSelection(.enabled)
                }
                Section("Rename") {
                    Button { newName = key.name; showRename = true } label: {
                        Label("Rename Key", systemImage: "pencil")
                    }
                }
                Section("Bound Servers") {
                    if boundServers.isEmpty {
                        Text("No servers are bound to this key")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        ForEach(boundServers) { server in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(server.name)
                                    Text(server.displayAddress)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                                Button {
                                    Task { await viewModel.deploy(key: key, to: server) }
                                } label: {
                                    if viewModel.deployingServerID == server.id {
                                        ProgressView()
                                    } else {
                                        Label("Deploy Public Key", systemImage: "paperplane")
                                            .font(.caption)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(viewModel.deployingServerID != nil || publicKey.isEmpty)
                            }
                        }
                    }
                }
            }
            .navigationTitle(key.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .alert("Rename Key", isPresented: $showRename) {
                TextField("Key Name", text: $newName)
                Button("Save") { viewModel.renameKey(key, to: newName) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Public Key Copied", isPresented: $showCopyConfirmation) {
                Button("OK", role: .cancel) {}
            }
            .confirmationDialog(
                "Public key deployed",
                isPresented: Binding(
                    get: { viewModel.deploymentSuccess != nil },
                    set: { if !$0 { viewModel.deploymentSuccess = nil } }
                )
            ) {
                Button("Switch Authentication") { viewModel.switchServerToDeployedKey() }
                Button("Later", role: .cancel) { viewModel.deploymentSuccess = nil }
            }
            .hostKeyConfirmation(
                decision: viewModel.pendingDeploymentHostKey,
                onTrust: { decision in Task { await viewModel.trustDeploymentHostKeyAndRetry(decision) } },
                onReject: { viewModel.rejectDeploymentHostKey() },
                onDismiss: { viewModel.pendingDeploymentHostKey = nil }
            )
            .onAppear {
                publicKey = viewModel.publicKey(for: key) ?? ""
                fingerprint = viewModel.fingerprint(for: key) ?? ""
                newName = key.name
            }
        }
    }

    private func copyPublicKey() {
        UIPasteboard.general.string = publicKey
        showCopyConfirmation = true
    }
}
