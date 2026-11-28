import Foundation
import SwiftData

@MainActor
@Observable
final class KeyVaultViewModel {
    var keys: [SSHKey] = []
    var isImporting = false
    var errorMessage: String?
    var didImportKey = false

    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func loadKeys() {
        do {
            keys = try modelContext.fetch(FetchDescriptor<SSHKey>(sortBy: [SortDescriptor(\.name)]))
        } catch {
            AppLogger.database.error("Failed to load SSH keys: \(error.localizedDescription)")
            errorMessage = String(localized: "SSH keys could not be loaded. Please retry.")
        }
    }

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
        let key = SSHKey(name: trimmedName)
        modelContext.insert(key)
        var didSaveMetadata = false
        do {
            try modelContext.save()
            didSaveMetadata = true
            try KeychainService.shared.savePrivateKey(privateKey, for: key.id)
            if !passphrase.isEmpty {
                try KeychainService.shared.savePassphrase(passphrase, for: key.id)
            }
            didImportKey = true
            loadKeys()
        } catch {
            AppLogger.keychain.error("Failed to import SSH key: \(error.localizedDescription)")
            if didSaveMetadata {
                modelContext.delete(key)
                do { try modelContext.save() }
                catch { AppLogger.database.error("Failed to roll back SSH key metadata: \(error.localizedDescription)") }
            } else {
                modelContext.rollback()
            }
            do { try KeychainService.shared.deletePrivateKey(for: key.id) }
            catch { AppLogger.keychain.error("Failed to roll back imported private key: \(error.localizedDescription)") }
            do { try KeychainService.shared.deletePassphrase(for: key.id) }
            catch { AppLogger.keychain.error("Failed to roll back imported passphrase: \(error.localizedDescription)") }
            errorMessage = String(localized: "Importing the SSH key failed. Please retry.") + " " + error.localizedDescription
        }
        isImporting = false
    }

    func referenceCount(for key: SSHKey) -> Int {
        do {
            return try modelContext.fetch(FetchDescriptor<Server>()).filter { $0.sshKeyId == key.id }.count
        } catch {
            AppLogger.database.error("Failed to inspect SSH key references: \(error.localizedDescription)")
            errorMessage = String(localized: "SSH key usage could not be checked. Please retry.")
            return 0
        }
    }

    func deleteKey(_ key: SSHKey) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<Server>())
            guard !servers.contains(where: { $0.sshKeyId == key.id }) else {
                errorMessage = String(localized: "This key is used by a server. Change the server authentication before deleting it.")
                return
            }
        } catch {
            AppLogger.database.error("Failed to inspect SSH key references: \(error.localizedDescription)")
            errorMessage = String(localized: "SSH key usage could not be checked. Please retry.")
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

        // 元数据提交后分别清理两个 Keychain 项；失败必须记录并展示。
        do { try KeychainService.shared.deletePrivateKey(for: key.id) }
        catch {
            AppLogger.keychain.error("Failed to delete vault private key: \(error.localizedDescription)")
            errorMessage = String(localized: "Key metadata was deleted, but Keychain cleanup failed.")
        }
        do { try KeychainService.shared.deletePassphrase(for: key.id) }
        catch {
            AppLogger.keychain.error("Failed to delete vault passphrase: \(error.localizedDescription)")
            errorMessage = String(localized: "Key metadata was deleted, but Keychain cleanup failed.")
        }
    }
}
