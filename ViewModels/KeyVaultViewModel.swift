import Foundation
import SwiftData

@MainActor
@Observable
final class KeyVaultViewModel {
    var keys: [SSHKey] = []
    var isImporting = false
    var errorMessage: String?
    var didImportKey = false

    var isGenerating = false
    var didGenerateKey = false
    var deployingServerID: UUID?
    var pendingDeployment: (key: SSHKey, server: Server, publicKey: String)?
    var pendingDeploymentHostKey: HostKeyDecision?
    var deploymentSuccess: (server: Server, key: SSHKey)?

    private let modelContext: ModelContext
    private let deploymentService = KeyDeploymentService()
    private let keychain = KeychainService.shared

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        deploymentService.onHostKeyDecision = { [weak self] decision in
            Task { @MainActor in self?.pendingDeploymentHostKey = decision }
        }
        loadKnownHosts()
    }

    func loadKeys() {
        do {
            keys = try modelContext.fetch(FetchDescriptor<SSHKey>(sortBy: [SortDescriptor(\.name)]))
        } catch {
            AppLogger.database.error("Failed to load SSH keys: \(error.localizedDescription)")
            errorMessage = String(localized: "SSH keys could not be loaded. Please retry.")
        }
    }

    private func loadKnownHosts() {
        do {
            let entries = try modelContext.fetch(FetchDescriptor<KnownHost>())
            deploymentService.configureKnownHosts(entries.map { ($0.host, $0.port, $0.fingerprint) })
        } catch {
            AppLogger.database.error("Failed to load known hosts for key deployment: \(error.localizedDescription)")
        }
    }

    // MARK: - 导入

    func importKey(name: String, privateKey: Data, passphrase: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "Enter a name for this SSH key.")
            return
        }
        guard !privateKey.isEmpty, String(decoding: privateKey, as: UTF8.self).contains("PRIVATE KEY") else {
            errorMessage = String(localized: "The selected file does not contain a private key.")
            return
        }
        guard !keys.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) else {
            errorMessage = String(localized: "An SSH key with this name already exists.")
            return
        }

        isImporting = true
        didImportKey = false
        errorMessage = nil
        let key = SSHKey(name: trimmedName, isPassphraseProtected: !passphrase.isEmpty)
        modelContext.insert(key)
        var didSaveMetadata = false
        do {
            try modelContext.save()
            didSaveMetadata = true
            try keychain.savePrivateKey(privateKey, for: key.id)
            if !passphrase.isEmpty { try keychain.savePassphrase(passphrase, for: key.id) }
            if let text = String(data: privateKey, encoding: .utf8),
               let publicKey = try? SSHKeyGenerator.publicKey(fromPrivateKey: text, comment: trimmedName) {
                try? keychain.savePublicKey(publicKey, for: key.id)
            }
            didImportKey = true
            loadKeys()
        } catch {
            rollback(key: key, didSaveMetadata: didSaveMetadata, context: "import SSH key")
            errorMessage = String(localized: "Importing the SSH key failed. Please retry.") + " " + error.localizedDescription
        }
        isImporting = false
    }

    // MARK: - 生成

    func generateKey(name: String, passphrase: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "Enter a name for this SSH key.")
            return
        }
        guard !keys.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) else {
            errorMessage = String(localized: "An SSH key with this name already exists.")
            return
        }

        isGenerating = true
        didGenerateKey = false
        errorMessage = nil
        do {
            let pair = try SSHKeyGenerator.generateEd25519(comment: trimmedName)
            let key = SSHKey(name: trimmedName)
            modelContext.insert(key)
            var didSaveMetadata = false
            do {
                try modelContext.save()
                didSaveMetadata = true
                try keychain.savePrivateKey(Data(pair.privateKey.utf8), for: key.id)
                if !passphrase.isEmpty { try keychain.savePassphrase(passphrase, for: key.id) }
                try keychain.savePublicKey(pair.publicKey, for: key.id)
                didGenerateKey = true
                loadKeys()
            } catch {
                rollback(key: key, didSaveMetadata: didSaveMetadata, context: "generate SSH key")
                errorMessage = String(localized: "Generating the SSH key failed. Please retry.") + " " + error.localizedDescription
            }
        } catch {
            errorMessage = String(localized: "Generating the SSH key failed. Please retry.") + " " + error.localizedDescription
            HapticManager.notification(.error)
        }
        isGenerating = false
    }

    private func rollback(key: SSHKey, didSaveMetadata: Bool, context: String) {
        AppLogger.keychain.error("Failed to \(context): rollback")
        if didSaveMetadata {
            modelContext.delete(key)
            do { try modelContext.save() }
            catch { AppLogger.database.error("Failed to roll back SSH key metadata: \(error.localizedDescription)") }
        } else {
            modelContext.rollback()
        }
        do { try keychain.deletePrivateKey(for: key.id) }
        catch { AppLogger.keychain.error("Failed to roll back private key: \(error.localizedDescription)") }
        do { try keychain.deletePassphrase(for: key.id) }
        catch { AppLogger.keychain.error("Failed to roll back passphrase: \(error.localizedDescription)") }
        do { try keychain.deletePublicKey(for: key.id) }
        catch { AppLogger.keychain.error("Failed to roll back public key: \(error.localizedDescription)") }
    }

    // MARK: - 管理

    func renameKey(_ key: SSHKey, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "Enter a name for this SSH key.")
            return
        }
        let oldName = key.name
        key.name = trimmed
        key.updatedAt = Date()
        do {
            try modelContext.save()
            loadKeys()
        } catch {
            key.name = oldName
            modelContext.rollback()
            errorMessage = String(localized: "Renaming the SSH key failed. Please retry.")
        }
    }

    func publicKey(for key: SSHKey) -> String? {
        if let stored = try? keychain.getPublicKey(for: key.id) { return stored }
        guard let data = try? keychain.getPrivateKey(for: key.id),
              let pem = String(data: data, encoding: .utf8),
              let derived = try? SSHKeyGenerator.publicKey(fromPrivateKey: pem, comment: key.name) else { return nil }
        try? keychain.savePublicKey(derived, for: key.id)
        return derived
    }

    func fingerprint(for key: SSHKey) -> String? {
        guard let publicKey = publicKey(for: key) else { return nil }
        return SSHKeyGenerator.fingerprint(forPublicKey: publicKey)
    }

    func servers(using key: SSHKey) -> [Server] {
        let keyID = key.id
        do {
            return try modelContext.fetch(FetchDescriptor<Server>()).filter { $0.sshKeyId == keyID }
        } catch {
            AppLogger.database.error("Failed to inspect SSH key references: \(error.localizedDescription)")
            errorMessage = String(localized: "SSH key usage could not be checked. Please retry.")
            return []
        }
    }

    func referenceCount(for key: SSHKey) -> Int { servers(using: key).count }

    func deleteKey(_ key: SSHKey) {
        guard servers(using: key).isEmpty else {
            errorMessage = String(localized: "This key is used by a server. Change the server authentication before deleting it.")
            return
        }
        modelContext.delete(key)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            AppLogger.database.error("Failed to delete SSH key metadata: \(error.localizedDescription)")
            errorMessage = String(localized: "Deleting the SSH key failed. Please retry.") + " " + error.localizedDescription
            return
        }
        loadKeys()
        do { try keychain.deletePrivateKey(for: key.id) }
        catch { errorMessage = String(localized: "Key metadata was deleted, but Keychain cleanup failed.") }
        do { try keychain.deletePassphrase(for: key.id) }
        catch { errorMessage = String(localized: "Key metadata was deleted, but Keychain cleanup failed.") }
        do { try keychain.deletePublicKey(for: key.id) }
        catch { errorMessage = String(localized: "Key metadata was deleted, but Keychain cleanup failed.") }
    }

    // MARK: - 公钥部署

    func deploy(key: SSHKey, to server: Server) async {
        guard let publicKey = publicKey(for: key) else {
            errorMessage = String(localized: "This key has no readable public key.")
            return
        }
        pendingDeployment = (key, server, publicKey)
        errorMessage = nil
        deployingServerID = server.id
        defer { deployingServerID = nil }

        do {
            let credentials = try credentials(for: server)
            try await deploymentService.deploy(
                publicKey: publicKey,
                to: server,
                password: credentials.password,
                privateKeyData: credentials.privateKeyData,
                passphrase: credentials.passphrase
            )
            pendingDeployment = nil
            pendingDeploymentHostKey = nil
            deploymentSuccess = (server, key)
            HapticManager.notification(.success)
        } catch KeyDeploymentError.hostKeyPending {
            // 等待 UI 确认 TOFU 决策，保留 pendingDeployment 以便信任后重试。
            HapticManager.notification(.warning)
        } catch {
            pendingDeployment = nil
            errorMessage = error.localizedDescription
            AppLogger.ssh.error("Key deployment failed: \(error.localizedDescription)")
            HapticManager.notification(.error)
        }
    }

    private func credentials(for server: Server) throws -> (
        password: String?, privateKeyData: Data?, passphrase: String?
    ) {
        if server.authMethod == .password {
            return (try keychain.getPassword(for: server.id), nil, nil)
        }
        let credentialID = server.privateKeyCredentialID
        guard let data = try keychain.getPrivateKey(for: credentialID) else {
            throw KeyDeploymentError.notConnected
        }
        let keyID = credentialID
        let records = try modelContext.fetch(FetchDescriptor<SSHKey>(predicate: #Predicate { $0.id == keyID }))
        let passphrase = records.first?.isPassphraseProtected == true
            ? try keychain.getPassphrase(for: credentialID)
            : nil
        return (nil, data, passphrase)
    }

    func trustDeploymentHostKeyAndRetry(_ decision: HostKeyDecision) async {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }
        do {
            let descriptor = FetchDescriptor<KnownHost>(predicate: #Predicate { $0.host == host && $0.port == port })
            if let existing = try modelContext.fetch(descriptor).first {
                existing.fingerprint = fingerprint
                existing.lastSeenAt = Date()
            } else {
                modelContext.insert(KnownHost(host: host, port: port, fingerprint: fingerprint))
            }
            try modelContext.save()
        } catch {
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.")
            return
        }
        deploymentService.rememberFingerprint(host: host, port: port, fingerprint: fingerprint)
        pendingDeploymentHostKey = nil
        guard let pending = pendingDeployment else { return }
        await deploy(key: pending.key, to: pending.server)
    }

    func rejectDeploymentHostKey() {
        pendingDeploymentHostKey = nil
        pendingDeployment = nil
        errorMessage = String(localized: "Host key rejected. Connection blocked.")
    }

    func switchServerToDeployedKey() {
        guard let success = deploymentSuccess else { return }
        success.server.authMethod = .privateKey
        success.server.sshKeyId = success.key.id
        do {
            try modelContext.save()
            HapticManager.notification(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
        deploymentSuccess = nil
    }
}
