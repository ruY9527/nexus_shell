import Foundation
import CryptoKit

/// 加密备份（`.nexusbackup`）的载荷与凭据记录。
///
/// 安全边界：整个结构体只存在于加解密的内存中，绝不写日志、绝不进入普通导出。
struct EncryptedBackupPayload: Codable, Equatable, Sendable {
    /// 内嵌的脱敏配置版本（与 `BackupEnvelope.currentVersion` 保持一致）
    var schemaVersion: Int
    var exportedAt: Date
    /// 非敏感配置（服务器元数据、分组引用、快捷命令、设置）
    var envelope: BackupEnvelope
    /// 用户显式勾选纳入的凭据（密码 / 私钥 / passphrase）
    var credentials: [BackupCredentialRecord]
}

/// 一条加密凭据记录。
struct BackupCredentialRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case password
        case privateKey
        case passphrase
    }

    /// 凭据归属的服务器
    var serverId: UUID
    /// Keychain 中的存储键（`sshKeyId ?? serverId`）
    var credentialId: UUID
    var kind: Kind
    /// 密码原文 / 私钥（base64）/ passphrase
    var value: String
}

enum EncryptedBackupError: LocalizedError, Equatable {
    case invalidFormat
    case unsupportedVersion(Int)
    case unsupportedKDF(Int)
    case weakPassphrase
    case decryptionFailed
    case corruptedPayload

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return String(localized: "This is not a valid Nexus Shell encrypted backup", comment: "Encrypted backup format error")
        case .unsupportedVersion(let version):
            return String(localized: "Unsupported encrypted backup version \(version)", comment: "Encrypted backup version error")
        case .unsupportedKDF(let id):
            return String(localized: "Unsupported key derivation method \(id)", comment: "Encrypted backup KDF error")
        case .weakPassphrase:
            return String(localized: "Passphrase must be at least 12 characters", comment: "Encrypted backup passphrase error")
        case .decryptionFailed:
            return String(localized: "Wrong passphrase or the file has been tampered with", comment: "Encrypted backup decryption error")
        case .corruptedPayload:
            return String(localized: "The encrypted backup content is corrupted", comment: "Encrypted backup payload error")
        }
    }
}

/// 主密码加密备份：PBKDF2-HMAC-SHA256 派生密钥 + AES-256-GCM 认证加密。
///
/// 文件布局（全部大端序）：
/// `"NXBK" | version(1) | kdf(1) | iterations(4) | salt(16) | nonce(12) | cipherLength(4) | cipher | tag(16)`
/// 校验通过前不产生任何副作用；`AES.GCM.open` 失败即代表口令错误或密文被篡改。
enum EncryptedBackupService {
    static let magic: [UInt8] = Array("NXBK".utf8)
    static let formatVersion: UInt8 = 1
    static let kdfPBKDF2SHA256: UInt8 = 1
    /// iPhone 上约 0.2–0.5s，兼顾抗暴力破解与体验
    static let defaultIterations: UInt32 = 120_000
    static let minimumPassphraseLength = 12
    static let saltLength = 16
    static let nonceLength = 12
    static let tagLength = 16
    static let keyByteCount = 32

    // MARK: - 格式识别

    /// 通过魔数判断是否为加密备份（普通 JSON 备份以此分流）。
    static func isEncryptedBackup(_ data: Data) -> Bool {
        data.count > magic.count && Array(data.prefix(magic.count)) == magic
    }

    // MARK: - 口令校验

    static func validate(passphrase: String) throws {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumPassphraseLength else { throw EncryptedBackupError.weakPassphrase }
    }

    // MARK: - 加密

    static func encrypt(
        _ payload: EncryptedBackupPayload,
        passphrase: String,
        iterations: UInt32 = defaultIterations
    ) throws -> Data {
        try validate(passphrase: passphrase)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)

        var saltBytes = [UInt8](repeating: 0, count: saltLength)
        // UInt8.random 使用 SystemRandomNumberGenerator，由系统 CSPRNG 支撑
        for index in saltBytes.indices { saltBytes[index] = UInt8.random(in: 0...255) }
        let salt = Data(saltBytes)

        let key = pbkdf2SHA256(password: passphrase, salt: salt, iterations: iterations)
        let nonce = try AES.GCM.Nonce(data: Data(randomBytes(count: nonceLength)))
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        let nonceBytes = sealed.nonce.withUnsafeBytes { Data($0) }

        var output = Data(magic)
        output.append(formatVersion)
        output.append(kdfPBKDF2SHA256)
        appendUInt32(iterations, to: &output)
        output.append(salt)
        output.append(nonceBytes)
        appendUInt32(UInt32(sealed.ciphertext.count), to: &output)
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    // MARK: - 解密

    static func decrypt(_ data: Data, passphrase: String) throws -> EncryptedBackupPayload {
        var reader = Reader(data: data)
        guard try reader.readBytes(count: magic.count) == magic else {
            throw EncryptedBackupError.invalidFormat
        }
        let version = try reader.readUInt8()
        guard version == formatVersion else {
            throw EncryptedBackupError.unsupportedVersion(Int(version))
        }
        let kdf = try reader.readUInt8()
        guard kdf == kdfPBKDF2SHA256 else {
            throw EncryptedBackupError.unsupportedKDF(Int(kdf))
        }
        let iterations = try reader.readUInt32()
        let salt = try reader.readData(count: saltLength)
        let nonceData = try reader.readData(count: nonceLength)
        let cipherLength = Int(try reader.readUInt32())
        let ciphertext = try reader.readData(count: cipherLength)
        let tag = try reader.readData(count: tagLength)
        // 尾部不允许有额外字节：防止把别的数据拼在同一文件里
        guard reader.remaining == 0 else { throw EncryptedBackupError.invalidFormat }

        let key = pbkdf2SHA256(password: passphrase, salt: salt, iterations: iterations)
        let nonce: AES.GCM.Nonce
        let box: AES.GCM.SealedBox
        do {
            nonce = try AES.GCM.Nonce(data: nonceData)
            box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw EncryptedBackupError.invalidFormat
        }

        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(box, using: key)
        } catch {
            // 口令错误与密文篡改在 GCM 校验层面不可区分，统一拒绝且不改动任何数据
            throw EncryptedBackupError.decryptionFailed
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(EncryptedBackupPayload.self, from: plaintext)
        } catch {
            throw EncryptedBackupError.corruptedPayload
        }
    }

    // MARK: - PBKDF2-HMAC-SHA256（RFC 8018）

    /// CryptoKit 未提供 PBKDF2，这里用 HMAC<SHA256> 按标准实现。
    static func pbkdf2SHA256(password: String, salt: Data, iterations: UInt32) -> SymmetricKey {
        let rounds = max(1, iterations)
        let passwordKey = SymmetricKey(data: Data(password.utf8))
        var derived = Data()
        var blockIndex: UInt32 = 1

        while derived.count < keyByteCount {
            var block = salt
            appendUInt32(blockIndex, to: &block)
            var u = Data(HMAC<SHA256>.authenticationCode(for: block, using: passwordKey))
            var accumulator = u
            if rounds > 1 {
                for _ in 1..<rounds {
                    u = Data(HMAC<SHA256>.authenticationCode(for: u, using: passwordKey))
                    for index in accumulator.indices {
                        accumulator[index] ^= u[index]
                    }
                }
            }
            derived.append(accumulator)
            blockIndex += 1
        }

        return SymmetricKey(data: derived.prefix(keyByteCount))
    }

    // MARK: - 字节工具

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        let bigEndian = value.bigEndian
        withUnsafeBytes(of: bigEndian) { data.append(contentsOf: $0) }
    }

    private static func randomBytes(count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return bytes
    }

    /// 顺序读取容器字节；越界一律视为格式错误，绝不做隐式补零。
    private struct Reader {
        let data: Data
        private var offset: Int = 0

        init(data: Data) { self.data = data }

        var remaining: Int { data.count - offset }

        mutating func readBytes(count: Int) throws -> [UInt8] {
            guard count >= 0, remaining >= count else { throw EncryptedBackupError.invalidFormat }
            let start = data.startIndex + offset
            let end = start + count
            offset += count
            return Array(data[start..<end])
        }

        mutating func readData(count: Int) throws -> Data {
            Data(try readBytes(count: count))
        }

        mutating func readUInt8() throws -> UInt8 {
            try readBytes(count: 1)[0]
        }

        mutating func readUInt32() throws -> UInt32 {
            let bytes = try readBytes(count: 4)
            return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
    }
}
