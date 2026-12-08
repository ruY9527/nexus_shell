import XCTest
@testable import nexus_shell

final class SSHKeyGeneratorTests: XCTestCase {
    func testGeneratedPairHasStandardOpenSSHFormat() throws {
        let pair = try SSHKeyGenerator.generateEd25519(comment: "test@nexus-shell")
        XCTAssertTrue(pair.privateKey.contains("-----BEGIN OPENSSH PRIVATE KEY-----"))
        XCTAssertTrue(pair.publicKey.hasPrefix("ssh-ed25519 "))
        XCTAssertTrue(pair.publicKey.hasSuffix(" test@nexus-shell"))
        XCTAssertTrue(pair.fingerprint.hasPrefix("SHA256:"))
        XCTAssertTrue(SSHKeyGenerator.isValidOpenSSHPublicKey(pair.publicKey))
    }

    func testPublicKeyDerivedFromGeneratedPrivateKeyMatches() throws {
        let pair = try SSHKeyGenerator.generateEd25519(comment: "roundtrip")
        let derived = try SSHKeyGenerator.publicKey(fromPrivateKey: pair.privateKey, comment: "roundtrip")
        XCTAssertEqual(derived, pair.publicKey)
        XCTAssertEqual(SSHKeyGenerator.fingerprint(forPublicKey: derived), pair.fingerprint)
    }

    func testGeneratedPrivateKeyIsAcceptedBySSHPrivateKeyLoader() throws {
        let pair = try SSHKeyGenerator.generateEd25519(comment: "loader")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ssh_key_generator_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(pair.privateKey.utf8).write(to: url)
        XCTAssertNoThrow(try SSHPrivateKeyLoader.loadPrivateKey(
            from: url.path, passphrase: nil, username: "root"
        ))
    }

    func testInvalidPublicKeysAreRejected() throws {
        let pair = try SSHKeyGenerator.generateEd25519(comment: "safe")
        XCTAssertFalse(SSHKeyGenerator.isValidOpenSSHPublicKey("ssh-rsa AAAAB3NzaC1yc2EAAA"))
        XCTAssertFalse(SSHKeyGenerator.isValidOpenSSHPublicKey("ssh-ed25519 !!!not-base64"))
        XCTAssertFalse(SSHKeyGenerator.isValidOpenSSHPublicKey(pair.publicKey + "\nrm -rf /"))
        XCTAssertThrowsError(try KeyDeploymentService.validatedPublicKey(pair.publicKey + "; rm -rf /"))
        XCTAssertThrowsError(try KeyDeploymentService.validatedPublicKey("ssh-ed25519 AAAA 'quote'"))
        XCTAssertNoThrow(try KeyDeploymentService.validatedPublicKey(pair.publicKey))
    }
}
