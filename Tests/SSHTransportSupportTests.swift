import Foundation
import XCTest
@testable import nexus_shell
import Crypto
import NIO
import NIOSSH

final class SSHTransportSupportTests: XCTestCase {

    // MARK: - Helpers

    /// Build a standards-compliant ssh-ed25519 public key line from deterministic bytes.
    /// Wire format: "ssh-ed25519" (length-prefixed) + 32 key bytes (length-prefixed), base64 encoded.
    private func makeEd25519PublicKey(seed: UInt8) throws -> NIOSSHPublicKey {
        func sshString(_ bytes: [UInt8]) -> [UInt8] {
            var result: [UInt8] = []
            let length = UInt32(bytes.count)
            result.append(UInt8(truncatingIfNeeded: length >> 24))
            result.append(UInt8(truncatingIfNeeded: length >> 16))
            result.append(UInt8(truncatingIfNeeded: length >> 8))
            result.append(UInt8(truncatingIfNeeded: length))
            result.append(contentsOf: bytes)
            return result
        }

        let algorithm = Array("ssh-ed25519".utf8)
        let keyBytes = [UInt8](repeating: seed, count: 32)
        let payload = sshString(algorithm) + sshString(keyBytes)
        let line = "ssh-ed25519 \(Data(payload).base64EncodedString()) test"
        return try NIOSSHPublicKey(openSSHPublicKey: line)
    }

    // MARK: - TOFU Validator Tests

    func testUnknownHostRejected() async throws {
        let validator = TOFUHostKeyValidator(knownFingerprints: [:], trustAllHostKeys: false)
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: Void.self)

        let mockKey = try makeEd25519PublicKey(seed: 1)
        let fingerprint = TOFUHostKeyValidator.fingerprint(for: mockKey)
        validator.setConnectionHost("example.com", port: 22)

        // validateHostKey 同步写入 pendingDecision 并 fail promise；
        // 主线程回调在 UI 层验证，这里直接读取挂起决策，避免依赖测试线程 runloop。
        validator.validateHostKey(hostKey: mockKey, validationCompletePromise: promise)

        guard let decision = validator.takePendingDecision() else {
            XCTFail("Expected a pending decision")
            return
        }
        guard case .newHost(let host, let port, let capturedFingerprint) = decision else {
            XCTFail("Expected newHost decision")
            return
        }
        XCTAssertEqual(host, "example.com")
        XCTAssertEqual(port, 22)
        XCTAssertEqual(capturedFingerprint, fingerprint)

        do {
            try await promise.futureResult.get()
            XCTFail("Expected host key validation to fail")
        } catch is TOFUValidationError {
            // expected: untrusted hosts are blocked
        }
    }

    func testKnownHostMatchingFingerprint() async throws {
        let mockKey = try makeEd25519PublicKey(seed: 2)
        let fingerprint = TOFUHostKeyValidator.fingerprint(for: mockKey)
        let validator = TOFUHostKeyValidator(
            knownFingerprints: ["example.com:22": fingerprint],
            trustAllHostKeys: false
        )
        validator.setConnectionHost("example.com", port: 22)
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: Void.self)

        validator.validateHostKey(hostKey: mockKey, validationCompletePromise: promise)

        do {
            try await promise.futureResult.get()
        } catch {
            XCTFail("Expected host key validation to succeed: \(error)")
        }
        XCTAssertNil(validator.takePendingDecision())
    }

    func testKnownHostChangedFingerprint() async throws {
        let originalKey = try makeEd25519PublicKey(seed: 3)
        let newKey = try makeEd25519PublicKey(seed: 4)
        let originalFingerprint = TOFUHostKeyValidator.fingerprint(for: originalKey)
        let newFingerprint = TOFUHostKeyValidator.fingerprint(for: newKey)
        XCTAssertNotEqual(originalFingerprint, newFingerprint)

        let validator = TOFUHostKeyValidator(
            knownFingerprints: ["example.com:22": originalFingerprint],
            trustAllHostKeys: false
        )
        validator.setConnectionHost("example.com", port: 22)
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: Void.self)

        validator.validateHostKey(hostKey: newKey, validationCompletePromise: promise)

        guard let decision = validator.takePendingDecision() else {
            XCTFail("Expected a pending decision")
            return
        }
        guard case .changed(let host, let port, let previous, let current) = decision else {
            XCTFail("Expected changed decision")
            return
        }
        XCTAssertEqual(host, "example.com")
        XCTAssertEqual(port, 22)
        XCTAssertEqual(previous, originalFingerprint)
        XCTAssertEqual(current, newFingerprint)

        do {
            try await promise.futureResult.get()
            XCTFail("Expected host key validation to fail")
        } catch is TOFUValidationError {
            // expected
        }
    }

    func testTrustAllHostKeys() async throws {
        let validator = TOFUHostKeyValidator(knownFingerprints: [:], trustAllHostKeys: true)
        validator.setConnectionHost("unknown.com", port: 22)
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: Void.self)

        validator.setOnHostKeyDecision { _ in
            XCTFail("No host key decision should be emitted in bypass mode")
        }
        validator.validateHostKey(
            hostKey: try makeEd25519PublicKey(seed: 5),
            validationCompletePromise: promise
        )

        do {
            try await promise.futureResult.get()
        } catch {
            XCTFail("Expected bypass to succeed: \(error)")
        }
        XCTAssertNil(validator.takePendingDecision())
    }

    func testFingerprintFormat() async throws {
        let key = try makeEd25519PublicKey(seed: 6)
        let fingerprint = TOFUHostKeyValidator.fingerprint(for: key)
        XCTAssertEqual(fingerprint, TOFUHostKeyValidator.fingerprint(for: key))

        XCTAssertTrue(fingerprint.hasPrefix("SHA256:"))
        let base64Part = String(fingerprint.dropFirst("SHA256:".count))
        XCTAssertFalse(base64Part.contains("="))
        let padded = base64Part + String(repeating: "=", count: (4 - base64Part.count % 4) % 4)
        XCTAssertNotNil(Data(base64Encoded: padded))
    }

    // MARK: - Private Key Loader Tests

    func testNonExistentKey() async throws {
        do {
            _ = try SSHPrivateKeyLoader.loadPrivateKey(
                from: "/nonexistent/path/id_ed25519",
                passphrase: nil,
                username: "user"
            )
            XCTFail("Expected fileNotFound error")
        } catch SSHPrivateKeyError.fileNotFound(let path) {
            XCTAssertEqual(path, "/nonexistent/path/id_ed25519")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInvalidKeyContent() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid_key_\(UUID().uuidString)").path
        try "not a valid key".write(toFile: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: tempFile) }

        do {
            _ = try SSHPrivateKeyLoader.loadPrivateKey(
                from: tempFile,
                passphrase: nil,
                username: "user"
            )
            XCTFail("Expected invalidKeyFormat error")
        } catch SSHPrivateKeyError.invalidKeyFormat {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUnsupportedPKCS8Key() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("pkcs8_\(UUID().uuidString)").path
        try "-----BEGIN PRIVATE KEY-----\nMIIB\n-----END PRIVATE KEY-----\n"
            .write(toFile: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: tempFile) }

        do {
            _ = try SSHPrivateKeyLoader.loadPrivateKey(
                from: tempFile,
                passphrase: nil,
                username: "user"
            )
            XCTFail("Expected unsupportedKeyType error")
        } catch SSHPrivateKeyError.unsupportedKeyType {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
