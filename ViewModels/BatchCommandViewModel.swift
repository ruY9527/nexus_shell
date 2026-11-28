import Foundation
import SwiftData

@MainActor
@Observable
final class BatchCommandViewModel {
    var selectedServerIDs: Set<UUID> = []
    var command = ""
    var results: [BatchCommandResult] = []
    var isRunning = false
    var errorMessage: String?
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func toggle(_ server: Server) {
        if selectedServerIDs.contains(server.id) { selectedServerIDs.remove(server.id) }
        else { selectedServerIDs.insert(server.id) }
    }

    func run(servers: [Server]) async {
        let selected = servers.filter { selectedServerIDs.contains($0.id) }
        guard !selected.isEmpty, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isRunning = true
        results = []
        var cleanupHandlers: [() -> Void] = []
        defer {
            cleanupHandlers.forEach { $0() }
            isRunning = false
        }

        do {
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
            let fingerprints = Dictionary(knownHosts.map { ("\($0.host):\($0.port)", $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
            var targets: [BatchCommandTarget] = []
            var preparationResults: [BatchCommandResult] = []
            for server in selected {
                do {
                    let password = server.authMethod == .password ? try KeychainService.shared.getPassword(for: server.id) : nil
                    let credentialID = server.privateKeyCredentialID
                    let passphrase = server.authMethod == .privateKey ? try KeychainService.shared.getPassphrase(for: credentialID) : nil
                    var keyPath: String?
                    if server.authMethod == .privateKey, let keyData = try KeychainService.shared.getPrivateKey(for: credentialID) {
                        let keyURL = FileManager.default.temporaryDirectory.appendingPathComponent("nx_batch_\(UUID().uuidString)")
                        guard FileManager.default.createFile(atPath: keyURL.path, contents: nil) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        cleanupHandlers.append {
                            do { try Data(repeating: 0, count: keyData.count).write(to: keyURL) }
                            catch { AppLogger.keychain.error("Failed to scrub batch private key: \(error.localizedDescription)") }
                            do { try FileManager.default.removeItem(at: keyURL) }
                            catch { AppLogger.keychain.error("Failed to remove batch private key: \(error.localizedDescription)") }
                        }
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
                        try keyData.write(to: keyURL, options: [])
                        keyPath = keyURL.path
                    }
                    targets.append(BatchCommandTarget(id: server.id, name: server.name,
                        connection: SSHConnectionTarget(host: server.host, port: server.port, username: server.username),
                        authMethod: server.authMethod, password: password, privateKeyPath: keyPath,
                        passphrase: passphrase, knownFingerprints: fingerprints))
                } catch {
                    AppLogger.keychain.error("Batch credential preparation failed for \(server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    preparationResults.append(BatchCommandResult(id: server.id, serverName: server.name, output: "",
                        error: String(localized: "Could not load stored credentials", comment: "Batch credential error"), duration: 0))
                }
            }
            let commandResults = await BatchCommandService.run(targets: targets, command: command)
            results = preparationResults + commandResults
        } catch {
            AppLogger.database.error("Batch host trust lookup failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to prepare batch command", comment: "Batch preparation error") + ": " + error.localizedDescription
        }
    }
}
