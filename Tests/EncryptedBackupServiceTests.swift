import XCTest
@testable import nexus_shell

/// 加密备份容器测试：往返、口令校验、篡改检测与格式边界。
@MainActor
final class EncryptedBackupServiceTests: XCTestCase {

    /// 测试用低迭代次数（生产为 120000），保证用例快速且不影响算法覆盖。
    private let testIterations: UInt32 = 1_000

    private func makePayload() -> EncryptedBackupPayload {
        let server = Server(name: "Web", host: "10.0.0.5", port: 22, username: "root")
        let rule = PortForwardRule(serverId: server.id, name: "Cache",
                                   bindHost: "127.0.0.1", bindPort: 6379,
                                   targetHost: "10.0.0.9", targetPort: 6379)
        let settings = BackupSettings(autoLockTimeout: 300, defaultPort: "22",
                                      sshConnectionTimeout: 10, sshCommandTimeout: 30,
                                      terminalFontSize: 14, terminalFontName: "Menlo",
                                      colorScheme: "System", hapticFeedback: true, language: "System")
        let envelope = BackupEnvelope(
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            servers: [ServerBackup(server: server)],
            quickCommands: [],
            portForwardRules: [PortForwardRuleBackup(rule: rule)],
            settings: settings
        )
        return EncryptedBackupPayload(
            schemaVersion: BackupEnvelope.currentVersion,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            envelope: envelope,
            credentials: [
                BackupCredentialRecord(serverId: server.id, credentialId: server.id,
                                       kind: .password, value: "hunter2-secret")
            ]
        )
    }

    private let passphrase = "correct horse battery"

    // MARK: - 往返

    func testEncryptDecryptRoundTrip() throws {
        let payload = makePayload()
        let data = try EncryptedBackupService.encrypt(payload, passphrase: passphrase, iterations: testIterations)

        XCTAssertTrue(EncryptedBackupService.isEncryptedBackup(data))
        XCTAssertEqual(data.count > 16, true)

        let restored = try EncryptedBackupService.decrypt(data, passphrase: passphrase)
        XCTAssertEqual(restored, payload)
        XCTAssertEqual(restored.credentials.first?.value, "hunter2-secret")
        XCTAssertEqual(restored.envelope.portForwardRules.count, 1)
    }

    func testCiphertextDoesNotLeakPlaintext() throws {
        let payload = makePayload()
        let data = try EncryptedBackupService.encrypt(payload, passphrase: passphrase, iterations: testIterations)
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(raw.contains("hunter2-secret"))
        XCTAssertFalse(raw.contains("10.0.0.5"))
        XCTAssertFalse(raw.contains("Web"))
    }

    func testSamePassphraseProducesDifferentCiphertext() throws {
        let payload = makePayload()
        let first = try EncryptedBackupService.encrypt(payload, passphrase: passphrase, iterations: testIterations)
        let second = try EncryptedBackupService.encrypt(payload, passphrase: passphrase, iterations: testIterations)
        // 随机 salt + nonce：同一载荷两次加密结果必须不同
        XCTAssertNotEqual(first, second)
    }

    // MARK: - 拒绝路径

    func testWrongPassphraseIsRejected() throws {
        let data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: "wrong horse battery")) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .decryptionFailed)
        }
    }

    func testTamperedCiphertextIsRejected() throws {
        var data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        // 翻转密文区中段的一个字节（salt/nonce 之后）
        let index = data.count - EncryptedBackupService.tagLength - 1
        data[index] ^= 0xFF
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .decryptionFailed)
        }
    }

    func testTamperedTagIsRejected() throws {
        var data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        data[data.count - 1] ^= 0xFF
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .decryptionFailed)
        }
    }

    func testTruncatedFileIsRejected() throws {
        let data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        let truncated = data.prefix(EncryptedBackupService.magic.count + 6)
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(Data(truncated), passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .invalidFormat)
        }
    }

    func testTrailingBytesAreRejected() throws {
        var data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        data.append(0x00)
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .invalidFormat)
        }
    }

    func testPlainJSONIsNotRecognizedAsEncryptedBackup() throws {
        let plain = try BackupService.export(servers: [], quickCommands: [])
        XCTAssertFalse(EncryptedBackupService.isEncryptedBackup(plain))
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(plain, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .invalidFormat)
        }
    }

    func testUnsupportedVersionIsRejected() throws {
        var data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        data[EncryptedBackupService.magic.count] = 99
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .unsupportedVersion(99))
        }
    }

    func testUnsupportedKDFIsRejected() throws {
        var data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: testIterations)
        data[EncryptedBackupService.magic.count + 1] = 7
        XCTAssertThrowsError(try EncryptedBackupService.decrypt(data, passphrase: passphrase)) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .unsupportedKDF(7))
        }
    }

    // MARK: - 口令强度

    func testWeakPassphraseIsRejectedOnEncrypt() {
        // 载荷先在主 actor 上构造，避免在断言自动闭包里跨隔离域调用
        let payload = makePayload()
        XCTAssertThrowsError(
            try EncryptedBackupService.encrypt(payload, passphrase: "short", iterations: testIterations)
        ) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .weakPassphrase)
        }
        XCTAssertNoThrow(try EncryptedBackupService.validate(passphrase: "twelve chars ok"))
        XCTAssertThrowsError(try EncryptedBackupService.validate(passphrase: "   ")) { error in
            XCTAssertEqual(error as? EncryptedBackupError, .weakPassphrase)
        }
    }

    // MARK: - PBKDF2

    func testPBKDF2IsDeterministicAndKeyLengthConstrained() {
        let salt = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
        let first = EncryptedBackupService.pbkdf2SHA256(password: passphrase, salt: salt, iterations: 500)
        let second = EncryptedBackupService.pbkdf2SHA256(password: passphrase, salt: salt, iterations: 500)
        let other = EncryptedBackupService.pbkdf2SHA256(password: passphrase + "x", salt: salt, iterations: 500)

        let firstBytes = first.withUnsafeBytes { Data($0) }
        let secondBytes = second.withUnsafeBytes { Data($0) }
        let otherBytes = other.withUnsafeBytes { Data($0) }

        XCTAssertEqual(firstBytes, secondBytes)
        XCTAssertNotEqual(firstBytes, otherBytes)
        XCTAssertEqual(firstBytes.count, EncryptedBackupService.keyByteCount)
    }

    func testHeaderCarriesRequestedIterations() throws {
        let data = try EncryptedBackupService.encrypt(makePayload(), passphrase: passphrase, iterations: 4_321)
        let start = EncryptedBackupService.magic.count + 2
        let bytes = Array(data[start..<(start + 4)])
        let iterations = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        XCTAssertEqual(iterations, 4_321)
    }
}
