import Foundation
import SwiftData
import Observation

@MainActor
@Observable
final class FileBrowserViewModel {
    let server: Server
    private let sftpService = SFTPService()
    private let keychainService: KeychainService = .shared
    private var modelContext: ModelContext?

    var files: [RemoteFileItem] = []
    var currentPath = "~"
    var isConnecting = false
    var isLoading = false
    var errorMessage: String?
    var pendingHostKey: HostKeyDecision?
    var exportData: Data?
    var exportFilename = "download"

    var isBusy: Bool { isConnecting || isLoading }

    init(server: Server) {
        self.server = server
        sftpService.onHostKeyDecision = { [weak self] decision in
            Task { @MainActor in
                self?.pendingHostKey = decision
                self?.isConnecting = false
            }
        }
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        do {
            let host = server.host
            let port = server.port
            let descriptor = FetchDescriptor<KnownHost>(predicate: #Predicate {
                $0.host == host && $0.port == port
            })
            let entries = try modelContext.fetch(descriptor)
            sftpService.configureKnownHosts(entries.map { ($0.host, $0.port, $0.fingerprint) })
        } catch {
            AppLogger.database.error("Failed to load SFTP known hosts: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        errorMessage = nil
        var cleanupTempKey: (() -> Void)?
        defer { cleanupTempKey?() }

        do {
            var password: String?
            var privateKeyPath: String?
            var passphrase: String?
            if server.authMethod == .password {
                password = try keychainService.getPassword(for: server.id)
            } else if let keyData = try keychainService.getPrivateKey(for: server.privateKeyCredentialID) {
                let keyByteCount = keyData.count
                passphrase = try keychainService.getPassphrase(for: server.privateKeyCredentialID)
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("sftp_\(server.id.uuidString)_\(UUID().uuidString)_key")
                cleanupTempKey = {
                    do {
                        try Data(repeating: 0, count: max(keyByteCount, 4096)).write(to: tempURL)
                    } catch {
                        AppLogger.keychain.error("Failed to scrub SFTP private key: \(error.localizedDescription)")
                    }
                    do {
                        try FileManager.default.removeItem(at: tempURL)
                    } catch {
                        AppLogger.keychain.error("Failed to remove SFTP private key: \(error.localizedDescription)")
                    }
                }
                try Data().write(to: tempURL)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
                try keyData.write(to: tempURL, options: [])
                privateKeyPath = tempURL.path
            }

            try await sftpService.connect(
                host: server.host, port: server.port, username: server.username,
                password: password, privateKeyPath: privateKeyPath, passphrase: passphrase
            )
            isConnecting = false
            await loadDirectory(at: "~")
        } catch SFTPError.hostKeyPending {
            isConnecting = false
        } catch {
            isConnecting = false
            errorMessage = error.localizedDescription
            AppLogger.sftp.error("SFTP connection failed: \(error.localizedDescription)")
            HapticManager.notification(.error)
        }
    }

    func loadDirectory(at path: String) async {
        guard !isConnecting else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await sftpService.listFiles(at: path)
            currentPath = RemoteFileItem.normalized(path: path)
            files = loaded
        } catch {
            errorMessage = error.localizedDescription
            AppLogger.sftp.error("Directory listing failed: \(error.localizedDescription)")
        }
    }

    func open(_ item: RemoteFileItem) async {
        guard item.isDirectory else { return }
        await loadDirectory(at: item.path)
    }

    func goToParent() async {
        guard currentPath != "/", currentPath != "~" else { return }
        await loadDirectory(at: RemoteFileItem.parent(of: currentPath))
    }

    func upload(from localURL: URL) async {
        let accessing = localURL.startAccessingSecurityScopedResource()
        defer { if accessing { localURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: localURL, options: [.mappedIfSafe])
            }.value
            isLoading = true
            errorMessage = nil
            let remotePath = RemoteFileItem.join(directory: currentPath, name: localURL.lastPathComponent)
            try await sftpService.upload(data, to: remotePath)
            isLoading = false
            HapticManager.notification(.success)
            await loadDirectory(at: currentPath)
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
            AppLogger.sftp.error("Upload failed: \(error.localizedDescription)")
            HapticManager.notification(.error)
        }
    }

    func download(_ item: RemoteFileItem) async {
        guard !item.isDirectory else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            exportData = try await sftpService.download(at: item.path)
            exportFilename = item.name
            HapticManager.notification(.success)
        } catch {
            errorMessage = error.localizedDescription
            AppLogger.sftp.error("Download failed: \(error.localizedDescription)")
            HapticManager.notification(.error)
        }
    }

    func createDirectory(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await sftpService.createDirectory(at: RemoteFileItem.join(directory: currentPath, name: trimmed))
            await loadDirectory(at: currentPath)
        } catch {
            errorMessage = error.localizedDescription
            AppLogger.sftp.error("Create directory failed: \(error.localizedDescription)")
        }
    }

    func trustHostKeyAndReconnect(_ decision: HostKeyDecision) async {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }
        guard let modelContext else {
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error")
            return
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
            AppLogger.database.error("Failed to save SFTP host key: \(error.localizedDescription)")
            errorMessage = String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error") + " " + error.localizedDescription
            return
        }
        sftpService.rememberFingerprint(host: host, port: port, fingerprint: fingerprint)
        pendingHostKey = nil
        await connect()
    }

    func rejectHostKey() {
        pendingHostKey = nil
        errorMessage = String(localized: "Host key rejected. Connection blocked.")
    }

    func disconnect() async {
        await sftpService.disconnect()
    }
}
