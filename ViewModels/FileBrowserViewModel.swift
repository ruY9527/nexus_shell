import Foundation
import SwiftData
import Observation

@MainActor
@Observable
final class FileBrowserViewModel {
    let server: Server
    let sftpService = SFTPService()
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

    // 文件维护与编辑器状态
    var transferProgress: Double?
    var transferDescription: String?
    var detailItem: RemoteFileItem?
    var editorItem: RemoteFileItem?
    var editorText = ""
    var renameItem: RemoteFileItem?
    var renameText = ""
    var deleteCandidate: RemoteFileItem?
    var originalEditorText = ""
    var transferTask: Task<Void, Never>?

    var isBusy: Bool { isConnecting || isLoading || transferProgress != nil }
    var isTransferring: Bool { transferProgress != nil }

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
        var tempKeyPath: String?
        defer { if let tempKeyPath { TemporaryPrivateKeyFile.cleanup(path: tempKeyPath) } }

        do {
            var password: String?
            var privateKeyPath: String?
            var passphrase: String?
            if server.authMethod == .password {
                password = try keychainService.getPassword(for: server.id)
            } else {
                let credentialID = server.privateKeyCredentialID
                if let keyData = try keychainService.getPrivateKey(for: credentialID) {
                    let records = try modelContext?.fetch(FetchDescriptor<SSHKey>(
                        predicate: #Predicate { $0.id == credentialID }
                    )) ?? []
                    if records.first?.isPassphraseProtected == true {
                        passphrase = try keychainService.getPassphrase(for: credentialID)
                    }
                    let path = try TemporaryPrivateKeyFile.create(keyData, prefix: "sftp_\(server.id.uuidString)")
                    tempKeyPath = path
                    privateKeyPath = path
                }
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
        transferTask?.cancel()
        transferTask = nil
        await sftpService.disconnect()
    }
}

// MARK: - 传输与文件维护动作见 FileBrowserViewModel+Actions.swift
