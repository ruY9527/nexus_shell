import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// 待写出的备份文件。普通备份与加密归档共用同一个 `fileExporter`——
/// 同一视图上挂两个 `fileExporter` 会互相抢占模态层，必须收口成单一来源。
private struct BackupExportRequest: Identifiable {
    let id = UUID()
    let data: Data
    let filename: String
}

@MainActor
struct BackupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: BackupViewModel?
    @State private var passphraseMode: BackupPassphraseSheet.Mode?
    @State private var exportRequest: BackupExportRequest?
    @State private var isAuthenticating = false
    @State private var isDeviceAuthAvailable = true
    /// 记住最后一次导出类型，写文件完成时才知道该报哪种成功文案
    @State private var lastExportWasEncrypted = false
    let onImport: @MainActor () -> Void

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        Group {
            if let viewModel {
                content(viewModel: viewModel)
            } else {
                ProgressView("Loading...")
            }
        }
        .navigationTitle("Backup & Restore")
        .background(palette.surfaceCanvas)
        // 口令面板与错误弹窗挂在最外层视图上：文件选择器挂在 List 上，
        // 拆成不同层级才不会互相抢占模态呈现。
        .sheet(item: $passphraseMode) { mode in
            BackupPassphraseSheet(mode: mode) { passphrase in
                guard let viewModel else { return }
                submit(passphrase, mode: mode, viewModel: viewModel)
            } onCancel: {
                if mode == .importBackup { viewModel?.cancelPendingEncryptedImport() }
                passphraseMode = nil
            }
        }
        .alert("Error", isPresented: errorBinding) {
            Button("OK") {
                viewModel?.errorMessage = nil
                // 解密失败时密文仍保留：重新打开口令面板让用户换口令重试
                if viewModel?.pendingEncryptedImport != nil {
                    Task {
                        try? await Task.sleep(for: .milliseconds(280))
                        passphraseMode = .importBackup
                    }
                }
            }
        } message: {
            Text(viewModel?.errorMessage ?? "")
        }
        .onAppear {
            isDeviceAuthAvailable = BiometricService.shared.isPasscodeAvailable
            if viewModel == nil { viewModel = BackupViewModel(modelContext: modelContext) }
        }
    }

    // MARK: - 主体

    @ViewBuilder
    private func content(viewModel: BackupViewModel) -> some View {
        List {
            Section {
                Label(String(localized: "Export servers, quick commands and settings", comment: "Backup contents"), systemImage: "shippingbox")
                Label(String(localized: "Passwords and private keys are never included", comment: "Backup secret exclusion"), systemImage: "lock.shield")
                    .foregroundStyle(palette.connected)
                Label(String(localized: "Trusted host keys are not imported", comment: "Backup TOFU exclusion"), systemImage: "checkmark.shield")
            } header: {
                Text("Backup Contents")
            }

            Section {
                Button {
                    startPlainExport(viewModel: viewModel)
                } label: {
                    Label("Export Backup", systemImage: "square.and.arrow.up")
                }
                Button {
                    viewModel.isImporting = true
                } label: {
                    Label("Import Backup", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Actions")
            } footer: {
                Text("Existing records with the same UUID are updated. Stored credentials are preserved.")
            }

            Section {
                Button {
                    startEncryptedExport(viewModel: viewModel)
                } label: {
                    HStack(spacing: 8) {
                        Label("Export Encrypted Backup", systemImage: "lock.doc")
                        if isAuthenticating || viewModel.isProcessingEncrypted {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isAuthenticating || viewModel.isProcessingEncrypted || !isDeviceAuthAvailable)
            } header: {
                Text("Encrypted Backup (.nexusbackup)")
            } footer: {
                if isDeviceAuthAvailable {
                    Text("Passwords, private keys and passphrases are included and sealed with AES-256-GCM using a key derived from a passphrase you choose. Device authentication is required before export.")
                } else {
                    Text("Set a device passcode to export credentials.")
                        .foregroundStyle(palette.error)
                }
            }

            if let status = viewModel.statusMessage {
                Section { Text(status).foregroundStyle(palette.connected) }
            }
        }
        .fileExporter(isPresented: exportBinding,
                      document: exportRequest.map { DataFileDocument(data: $0.data) },
                      contentType: .data,
                      defaultFilename: exportRequest?.filename ?? "NexusShell-Backup.nxbackup") { result in
            switch result {
            case .success:
                viewModel.statusMessage = lastExportWasEncrypted
                    ? String(localized: "Encrypted backup saved. Keep the passphrase safe — it cannot be recovered.", comment: "Encrypted export success")
                    : String(localized: "Backup saved", comment: "Backup export success")
            case .failure(let error):
                viewModel.errorMessage = String(localized: "Export failed", comment: "Backup export write error") + ": " + error.localizedDescription
            }
        }
        .fileImporter(isPresented: importingBinding(viewModel: viewModel),
                      allowedContentTypes: [.data, .json]) { result in
            switch result {
            case .success(let url):
                viewModel.importBackup(from: url) { onImport() }
                // 普通备份直接完成；加密归档在这里转入口令面板。
                // 必须等文件选择器退场后再呈现，否则两层模态会互相吞掉。
                if viewModel.isAwaitingPassphrase {
                    Task {
                        try? await Task.sleep(for: .milliseconds(320))
                        passphraseMode = .importBackup
                    }
                }
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 绑定

    private var exportBinding: Binding<Bool> {
        Binding(get: { exportRequest != nil }, set: { presented in if !presented { exportRequest = nil } })
    }

    private func importingBinding(viewModel: BackupViewModel) -> Binding<Bool> {
        Binding(get: { viewModel.isImporting }, set: { viewModel.isImporting = $0 })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { viewModel?.errorMessage != nil },
                set: { presented in if !presented { viewModel?.errorMessage = nil } })
    }

    // MARK: - 流程

    private func startPlainExport(viewModel: BackupViewModel) {
        viewModel.exportData = nil
        viewModel.prepareExport()
        guard let data = viewModel.exportData else { return }
        lastExportWasEncrypted = false
        exportRequest = BackupExportRequest(data: data, filename: viewModel.exportFilename)
    }

    /// 加密导出前必须先通过生物识别 / 设备密码核验，核验失败一律中止。
    private func startEncryptedExport(viewModel: BackupViewModel) {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task {
            defer { isAuthenticating = false }
            do {
                let success = try await BiometricService.shared.authenticateWithDevicePasscode(
                    reason: String(localized: "Authenticate to export your credentials", comment: "Encrypted export authentication reason")
                )
                guard success else { return }
                passphraseMode = .export
            } catch {
                AppLogger.backup.error("Encrypted export authentication failed: \(error.localizedDescription, privacy: .public)")
                viewModel.errorMessage = error.localizedDescription
            }
        }
    }

    private func submit(_ passphrase: String, mode: BackupPassphraseSheet.Mode, viewModel: BackupViewModel) {
        passphraseMode = nil
        Task {
            // 先等口令面板退场：SwiftUI 不允许同时叠两层模态（面板 + 文件导出 / 错误弹窗）
            try? await Task.sleep(for: .milliseconds(320))
            switch mode {
            case .export:
                viewModel.encryptedExportData = nil
                await viewModel.prepareEncryptedExport(passphrase: passphrase)
                guard let data = viewModel.encryptedExportData else { return }
                lastExportWasEncrypted = true
                exportRequest = BackupExportRequest(data: data, filename: viewModel.encryptedFilename)
                viewModel.encryptedExportData = nil
            case .importBackup:
                await viewModel.importEncryptedBackup(passphrase: passphrase) { onImport() }
            }
        }
    }
}
