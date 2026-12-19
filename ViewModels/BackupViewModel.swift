import Foundation
import SwiftData

@MainActor
@Observable
final class BackupViewModel {
    var isImporting = false
    var exportData: Data?
    var exportFilename = "NexusShell-Backup.nxbackup"
    var statusMessage: String?
    var errorMessage: String?
    private let modelContext: ModelContext

    // MARK: - 加密备份（3.2）

    /// 加密导出产物与默认文件名（由视图取出后立即清空）
    var encryptedExportData: Data?
    var encryptedFilename = "NexusShell-Encrypted.nexusbackup"
    /// 待用户输入口令的密文（导入流程）；失败时保留，允许换口令重试
    var pendingEncryptedImport: Data?
    var isAwaitingPassphrase = false
    /// PBKDF2 派生与 AES-GCM 加解密在后台线程运行期间置为 true
    var isProcessingEncrypted = false

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    // MARK: - 标准（脱敏）备份

    func prepareExport() {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<Server>(sortBy: [SortDescriptor(\.createdAt)]))
            let commands = try modelContext.fetch(FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)]))
            let rules = try modelContext.fetch(FetchDescriptor<PortForwardRule>(sortBy: [SortDescriptor(\.createdAt)]))
            exportData = try BackupService.export(servers: servers, quickCommands: commands, portForwardRules: rules)
            exportFilename = "NexusShell-\(Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))).nxbackup"
        } catch {
            AppLogger.database.error("Backup export failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to export backup", comment: "Backup export error") + ": " + error.localizedDescription
        }
    }

    /// 导入普通（脱敏）备份；若文件是加密归档则转入口令流程并提前返回。
    func importBackup(from url: URL, completion: @escaping () -> Void) {
        isImporting = true
        defer { isImporting = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            // 加密归档走口令流程，绝不能当成损坏的 JSON 报错
            if EncryptedBackupService.isEncryptedBackup(data) {
                pendingEncryptedImport = data
                isAwaitingPassphrase = true
                return
            }
            let summary = try BackupService.importBackup(from: data, modelContext: modelContext)
            statusMessage = String(localized: "Import complete: \(summary.insertedServers) servers added, \(summary.updatedServers) updated", comment: "Backup import result")
            completion()
        } catch {
            AppLogger.database.error("Backup import failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to import backup", comment: "Backup import error") + ": " + error.localizedDescription
        }
    }

    // MARK: - 加密导出

    /// 生成加密归档。凭据取自 Keychain，只存在于内存载荷内，绝不经由普通导出。
    /// 调用前视图必须已完成生物识别 / 设备密码核验。
    /// PBKDF2 派生与 AES-GCM 加密在后台线程执行，避免阻塞主线程 UI。
    func prepareEncryptedExport(passphrase: String) async {
        isProcessingEncrypted = true
        defer { isProcessingEncrypted = false }
        do {
            try EncryptedBackupService.validate(passphrase: passphrase)
            let servers = try modelContext.fetch(FetchDescriptor<Server>(sortBy: [SortDescriptor(\.createdAt)]))
            let commands = try modelContext.fetch(FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)]))
            let rules = try modelContext.fetch(FetchDescriptor<PortForwardRule>(sortBy: [SortDescriptor(\.createdAt)]))
            let envelope = BackupEnvelope(
                exportedAt: Date(),
                servers: servers.map(ServerBackup.init),
                quickCommands: commands.map(QuickCommandBackup.init),
                portForwardRules: rules.map(PortForwardRuleBackup.init),
                settings: .current()
            )
            let payload = EncryptedBackupPayload(
                schemaVersion: BackupEnvelope.currentVersion,
                exportedAt: Date(),
                envelope: envelope,
                credentials: try collectCredentials(servers: servers)
            )
            let sealed = try await Task.detached(priority: .userInitiated) {
                try EncryptedBackupService.encrypt(payload, passphrase: passphrase)
            }.value
            encryptedExportData = sealed
            encryptedFilename = "NexusShell-\(Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))).nexusbackup"
        } catch let error as EncryptedBackupError {
            errorMessage = error.errorDescription
        } catch {
            AppLogger.backup.error("Encrypted export failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to create encrypted backup", comment: "Encrypted export error") + ": " + error.localizedDescription
        }
    }

    // MARK: - 加密导入

    /// 用口令解密并导入。口令错误或密文被篡改时直接拒绝，且不修改任何现有数据。
    /// PBKDF2 派生与 AES-GCM 解密在后台线程执行，避免阻塞主线程 UI。
    func importEncryptedBackup(passphrase: String, completion: @escaping () -> Void) async {
        guard let data = pendingEncryptedImport else { return }
        isImporting = true
        isProcessingEncrypted = true
        defer {
            isImporting = false
            isProcessingEncrypted = false
        }

        let payload: EncryptedBackupPayload
        do {
            payload = try await Task.detached(priority: .userInitiated) {
                try EncryptedBackupService.decrypt(data, passphrase: passphrase)
            }.value
        } catch let error as EncryptedBackupError {
            // 保留密文以便换口令重试；现有数据一字未动
            errorMessage = error.errorDescription
            return
        } catch {
            AppLogger.backup.error("Encrypted import failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to open encrypted backup", comment: "Encrypted import error")
            return
        }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let envelopeData = try encoder.encode(payload.envelope)
            let summary = try BackupService.importBackup(from: envelopeData, modelContext: modelContext)
            let restoredKeys = try restoreCredentials(payload.credentials)
            pendingEncryptedImport = nil
            isAwaitingPassphrase = false
            statusMessage = String(
                localized: "Import complete: \(summary.insertedServers) servers added, \(summary.updatedServers) updated, \(restoredKeys) credentials restored",
                comment: "Encrypted import result"
            )
            completion()
        } catch {
            AppLogger.backup.error("Encrypted import failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to import encrypted backup", comment: "Encrypted import error") + ": " + error.localizedDescription
        }
    }

    func cancelPendingEncryptedImport() {
        pendingEncryptedImport = nil
        isAwaitingPassphrase = false
    }

    // MARK: - 凭据搬运（仅内存）

    private func collectCredentials(servers: [Server]) throws -> [BackupCredentialRecord] {
        var records: [BackupCredentialRecord] = []
        for server in servers {
            let credentialID = server.privateKeyCredentialID
            switch server.authMethod {
            case .password:
                if let password = try KeychainService.shared.getPassword(for: server.id) {
                    records.append(BackupCredentialRecord(
                        serverId: server.id,
                        credentialId: server.id,
                        kind: .password,
                        value: password
                    ))
                }
            case .privateKey:
                if let keyData = try KeychainService.shared.getPrivateKey(for: credentialID) {
                    records.append(BackupCredentialRecord(
                        serverId: server.id,
                        credentialId: credentialID,
                        kind: .privateKey,
                        value: keyData.base64EncodedString()
                    ))
                }
                // passphrase 仅在密钥被标记为受口令保护时读取，避免给明文密钥塞多余数据
                if isPassphraseProtected(credentialID: credentialID),
                   let passphrase = try KeychainService.shared.getPassphrase(for: credentialID) {
                    records.append(BackupCredentialRecord(
                        serverId: server.id,
                        credentialId: credentialID,
                        kind: .passphrase,
                        value: passphrase
                    ))
                }
            }
        }
        return records
    }

    private func isPassphraseProtected(credentialID: UUID) -> Bool {
        let identifier = credentialID
        let descriptor = FetchDescriptor<SSHKey>(predicate: #Predicate { $0.id == identifier })
        guard let record = try? modelContext.fetch(descriptor).first else { return false }
        return record.isPassphraseProtected
    }

    /// 把解密出的凭据写回 Keychain，返回成功条数。
    @discardableResult
    private func restoreCredentials(_ records: [BackupCredentialRecord]) throws -> Int {
        var restored = 0
        for record in records {
            switch record.kind {
            case .password:
                try KeychainService.shared.savePassword(record.value, for: record.serverId)
            case .privateKey:
                guard let keyData = Data(base64Encoded: record.value) else {
                    AppLogger.backup.error("Skipped malformed private key record: \(record.credentialId.uuidString, privacy: .public)")
                    continue
                }
                try KeychainService.shared.savePrivateKey(keyData, for: record.credentialId)
            case .passphrase:
                try KeychainService.shared.savePassphrase(record.value, for: record.credentialId)
            }
            restored += 1
        }
        return restored
    }
}
