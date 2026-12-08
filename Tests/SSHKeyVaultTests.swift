import XCTest
import SwiftData
@testable import nexus_shell

@MainActor
final class SSHKeyVaultTests: XCTestCase {
    func testLegacyServerFallsBackToServerID() {
        let server = Server(name: "Legacy", host: "legacy.local", username: "root", authMethod: .privateKey)
        XCTAssertNil(server.sshKeyId)
        XCTAssertEqual(server.privateKeyCredentialID, server.id)
    }

    func testBoundServerUsesVaultKeyID() {
        let keyID = UUID()
        let server = Server(name: "Vault", host: "vault.local", username: "root", authMethod: .privateKey, sshKeyId: keyID)
        XCTAssertEqual(server.sshKeyId, keyID)
        XCTAssertEqual(server.privateKeyCredentialID, keyID)
        XCTAssertNotEqual(server.privateKeyCredentialID, server.id)
    }

    func testLegacyCodableWithoutSSHKeyIDRemainsCompatible() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"Legacy","host":"legacy.local","port":22,"username":"root","authMethod":"privateKey","tags":[],"createdAt":0,"notes":"","color":"#007AFF"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let server = try decoder.decode(Server.self, from: Data(json.utf8))
        XCTAssertNil(server.sshKeyId)
        XCTAssertEqual(server.privateKeyCredentialID, server.id)
    }

    func testServerCodableRoundTripPreservesSSHKeyID() throws {
        let keyID = UUID()
        let original = Server(name: "Vault", host: "vault.local", username: "root", authMethod: .privateKey, sshKeyId: keyID)
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(Server.self, from: data)
        XCTAssertEqual(restored.sshKeyId, keyID)
    }

    func testReferencedVaultKeyCannotBeDeleted() throws {
        let container = try ModelContainer(for: Server.self, SSHKey.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let key = SSHKey(name: "Shared")
        let server = Server(name: "Web", host: "web.local", username: "root", authMethod: .privateKey, sshKeyId: key.id)
        context.insert(key)
        context.insert(server)
        try context.save()
        let viewModel = KeyVaultViewModel(modelContext: context)
        viewModel.loadKeys()
        viewModel.deleteKey(key)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SSHKey>()).count, 1)
        XCTAssertNotNil(viewModel.errorMessage)
    }

    func testBackupPreservesOnlyNonSecretKeyReference() throws {
        let container = try ModelContainer(for: Server.self, QuickCommand.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let keyID = UUID()
        let server = Server(name: "Vault", host: "vault.local", username: "root", authMethod: .privateKey, sshKeyId: keyID)
        let data = try BackupService.export(servers: [server], quickCommands: [], defaults: makeDefaults())
        let target = try ModelContainer(for: Server.self, QuickCommand.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        _ = try BackupService.importBackup(from: data, modelContext: ModelContext(target), defaults: makeDefaults())
        let restored = try ModelContext(target).fetch(FetchDescriptor<Server>()).first
        XCTAssertEqual(restored?.sshKeyId, keyID)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let serverObject = try XCTUnwrap((json["servers"] as? [[String: Any]])?.first)
        XCTAssertEqual(serverObject["authMethod"] as? String, "privateKey")
        XCTAssertEqual(serverObject["sshKeyId"] as? String, keyID.uuidString)
        XCTAssertNil(serverObject["privateKey"])
        XCTAssertNil(serverObject["passphrase"])
        _ = container
    }

    func testGeneratedKeyDefaultsToUnencryptedPrivateKey() {
        let key = SSHKey(name: "Generated")
        XCTAssertFalse(key.isPassphraseProtected)
        let imported = SSHKey(name: "Imported", isPassphraseProtected: true)
        XCTAssertTrue(imported.isPassphraseProtected)
    }

    func testServersUsingKeyAreFilteredByVaultID() throws {
        let container = try ModelContainer(for: Server.self, SSHKey.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let key = SSHKey(name: "Vault")
        let bound = Server(name: "Bound", host: "a.local", username: "root", authMethod: .privateKey, sshKeyId: key.id)
        let other = Server(name: "Other", host: "b.local", username: "root", authMethod: .privateKey, sshKeyId: UUID())
        context.insert(key); context.insert(bound); context.insert(other)
        try context.save()
        let viewModel = KeyVaultViewModel(modelContext: context)
        XCTAssertEqual(viewModel.servers(using: key).map(\.name), ["Bound"])
        XCTAssertEqual(viewModel.referenceCount(for: key), 1)
    }

    func testRenameKeyUpdatesMetadata() throws {
        let container = try ModelContainer(for: SSHKey.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let key = SSHKey(name: "Old")
        context.insert(key)
        try context.save()
        let viewModel = KeyVaultViewModel(modelContext: context)
        viewModel.renameKey(key, to: "New")
        XCTAssertEqual(key.name, "New")
        XCTAssertEqual(try context.fetch(FetchDescriptor<SSHKey>()).first?.name, "New")
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "SSHKeyVaultTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
