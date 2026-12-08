import Foundation
import Crypto

enum SSHKeyGeneratorError: LocalizedError {
    case invalidPublicKey
    case unsupportedPrivateKey
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .invalidPublicKey: return String(localized: "Invalid OpenSSH public key")
        case .unsupportedPrivateKey: return String(localized: "Unsupported private key format")
        case .exportFailed: return String(localized: "Failed to export SSH key")
        }
    }
}

/// 生成的密钥对：私钥为未加密的标准 OpenSSH 文本，公钥/指纹可直接展示。
struct GeneratedSSHKeyPair: Sendable {
    let privateKey: String
    let publicKey: String
    let fingerprint: String
}

/// 基于 CryptoKit Curve25519 的 Ed25519 密钥生成与 OpenSSH 编解码。
/// ECDSA P-256 可按同一 wire-format 结构扩展，但 Citadel 0.12.1 的私钥加载器
/// 仅支持 Ed25519/RSA，因此当前只生成 Ed25519。
enum SSHKeyGenerator {
    private static let keyType = "ssh-ed25519"
    private static let defaultComment = "nexus-shell"

    // MARK: - 生成

    static func generateEd25519(comment: String = defaultComment) throws -> GeneratedSSHKeyPair {
        let privateKey = Curve25519.Signing.PrivateKey()
        let seed = privateKey.rawRepresentation
        let rawPublicKey = privateKey.publicKey.rawRepresentation
        let cleanComment = sanitizedComment(comment)
        let publicWire = wireString(Data(keyType.utf8)) + wireString(rawPublicKey)
        let publicKey = "\(keyType) \(publicWire.base64EncodedString()) \(cleanComment)"

        var check = UInt32.random(in: 0...UInt32.max)
        var privateBlob = Data()
        privateBlob.append(u32(check))
        privateBlob.append(u32(check))
        privateBlob.append(wireString(Data(keyType.utf8)))
        privateBlob.append(wireString(rawPublicKey))
        privateBlob.append(wireString(seed + rawPublicKey))
        privateBlob.append(wireString(Data(cleanComment.utf8)))
        let blockSize = 8
        let padding = blockSize - (privateBlob.count % blockSize)
        privateBlob.append(Data(repeating: UInt8(padding), count: padding))

        var body = Data("openssh-key-v1\u{0}".utf8)
        body.append(wireString(Data("none".utf8)))     // cipher
        body.append(wireString(Data("none".utf8)))     // kdf
        body.append(wireString(Data()))                // kdf options
        body.append(u32(1))                            // number of keys
        body.append(wireString(publicWire))
        body.append(wireString(privateBlob))

        let encoded = body.base64EncodedString()
        let lines = stride(from: 0, to: encoded.count, by: 70).map { index in
            String(encoded[index..<encoded.index(index, offsetBy: 70, limitedBy: encoded.endIndex) ?? encoded.endIndex])
        }
        let pem = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        \(lines.joined(separator: "\n"))
        -----END OPENSSH PRIVATE KEY-----
        """
        guard let fingerprint = fingerprint(forPublicKey: publicKey) else {
            throw SSHKeyGeneratorError.exportFailed
        }
        return GeneratedSSHKeyPair(privateKey: pem, publicKey: publicKey, fingerprint: fingerprint)
    }

    // MARK: - 解析

    /// 从生成的 OpenSSH 私钥文本恢复标准公钥字符串。
    static func publicKey(fromPrivateKey pem: String, comment: String? = nil) throws -> String {
        let payload = pem.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let blob = Data(base64Encoded: payload) else {
            throw SSHKeyGeneratorError.unsupportedPrivateKey
        }
        let marker = Data("openssh-key-v1\u{0}".utf8)
        guard blob.starts(with: marker) else {
            throw SSHKeyGeneratorError.unsupportedPrivateKey
        }
        var reader = WireReader(data: blob, offset: marker.count)
        _ = try reader.readString() // cipher
        _ = try reader.readString() // kdf
        _ = try reader.readString() // kdf options
        let keyCount = try reader.readUInt32()
        guard keyCount == 1 else { throw SSHKeyGeneratorError.unsupportedPrivateKey }
        let publicWire = try reader.readString()
        return try publicKeyString(fromWire: publicWire, comment: comment)
    }

    /// 严格解析单行 `ssh-ed25519 AAAA... [comment]` 公钥。
    static func parsedPublicKey(_ value: String) throws -> (wire: Data, rawKey: Data, comment: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: { $0.isNewline || $0.isControl }) else {
            throw SSHKeyGeneratorError.invalidPublicKey
        }
        let parts = trimmed.split(separator: " ").map(String.init)
        guard parts.count == 2 || parts.count == 3, parts[0] == keyType,
              let wire = Data(base64Encoded: parts[1]) else {
            throw SSHKeyGeneratorError.invalidPublicKey
        }
        var reader = WireReader(data: wire, offset: 0)
        let embeddedType = String(data: try reader.readString(), encoding: .utf8)
        let rawKey = try reader.readString()
        guard embeddedType == keyType, rawKey.count == 32, reader.isAtEnd else {
            throw SSHKeyGeneratorError.invalidPublicKey
        }
        let comment = parts.count == 3 ? parts[2] : defaultComment
        return (wire, rawKey, comment)
    }

    static func isValidOpenSSHPublicKey(_ value: String) -> Bool {
        (try? parsedPublicKey(value)) != nil
    }

    static func fingerprint(forPublicKey value: String) -> String? {
        guard let parsed = try? parsedPublicKey(value) else { return nil }
        let digest = SHA256.hash(data: parsed.rawKey)
        let encoded = Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(encoded)"
    }

    // MARK: - Wire Format

    private static func u32(_ value: UInt32) -> Data {
        var bigEndian = value.bigEndian
        var bytes: [UInt8] = []
        withUnsafeBytes(of: &bigEndian) { bytes.append(contentsOf: $0) }
        return Data(bytes)
    }

    private static func wireString(_ data: Data) -> Data {
        var result = u32(UInt32(data.count))
        result.append(data)
        return result
    }

    private static func publicKeyString(fromWire wire: Data, comment: String?) throws -> String {
        var reader = WireReader(data: wire, offset: 0)
        let type = String(data: try reader.readString(), encoding: .utf8)
        _ = try reader.readString()
        guard type == keyType, reader.isAtEnd else {
            throw SSHKeyGeneratorError.unsupportedPrivateKey
        }
        return "\(keyType) \(wire.base64EncodedString()) \(sanitizedComment(comment ?? defaultComment))"
    }

    private static func sanitizedComment(_ value: String) -> String {
        let allowed = value.unicodeScalars.filter { scalar in
            (scalar.value >= 33 && scalar.value <= 126) && !["'", "\"", "$", "`", ";", "|", "&", "\\"].contains(Character(scalar))
        }
        let cleaned = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? defaultComment : String(cleaned.prefix(64))
    }

    private struct WireReader {
        private let data: Data
        private var offset: Int

        init(data: Data, offset: Int) {
            self.data = data
            self.offset = offset
        }

        var isAtEnd: Bool { offset == data.count }

        mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= data.count else { throw SSHKeyGeneratorError.invalidPublicKey }
            let bytes = Array(data.subdata(in: offset..<(offset + 4)))
            let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            offset += 4
            return value
        }

        mutating func readString() throws -> Data {
            let length = Int(try readUInt32())
            guard length >= 0, offset + length <= data.count else {
                throw SSHKeyGeneratorError.invalidPublicKey
            }
            let value = data.subdata(in: offset..<(offset + length))
            offset += length
            return value
        }
    }
}
