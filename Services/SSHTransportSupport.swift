import Foundation
import Crypto
import NIOCore
import NIOSSH
import Citadel

// MARK: - TOFU Host Key Validator

/// Errors specific to TOFU validation.
enum TOFUValidationError: Error, LocalizedError {
    case hostKeyPending(HostKeyDecision)

    var errorDescription: String? {
        switch self {
        case .hostKeyPending(let decision):
            switch decision {
            case .newHost(let host, let port, let fingerprint):
                return "New host key for \(host):\(port) - \(fingerprint)"
            case .changed(let host, let port, let previous, let current):
                return "Host key changed for \(host):\(port) - previous: \(previous), current: \(current)"
            }
        }
    }
}

/// A host key validator that implements Trust-On-First-Use (TOFU) logic.
///
/// Citadel's `SSHHostKeyValidator.custom(_:)` wraps this delegate. The delegate
/// callback carries only the host key (no host/port), so the connection target
/// is supplied by `setConnectionHost(_:port:)` immediately before connecting.
/// Every decision that is not explicitly trusted fails the promise: untrusted
/// hosts are never allowed through.
final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var knownFingerprints: [String: String]
    private var trustAllHostKeys: Bool
    private var onHostKeyDecision: ((HostKeyDecision) -> Void)?
    private var pendingDecision: HostKeyDecision?
    private var host: String = ""
    private var port: Int = 0

    init(
        knownFingerprints: [String: String] = [:],
        trustAllHostKeys: Bool = false,
        onHostKeyDecision: ((HostKeyDecision) -> Void)? = nil
    ) {
        self.knownFingerprints = knownFingerprints
        self.trustAllHostKeys = trustAllHostKeys
        self.onHostKeyDecision = onHostKeyDecision
    }

    /// Stable fingerprint used by both the validator and the UI.
    ///
    /// NIOSSHPublicKey (0.12.1 / NIOSSH fork) exposes no public raw-key accessor.
    /// Upstream swift-nio-ssh still keeps `backingKey` internal and only offers
    /// `init(openSSHPublicKey:)` (no reverse serialisation, see apple/swift-nio-ssh#68),
    /// so this hashes the canonical mirrored representation instead. The same
    /// function is used when persisting and when validating, keeping TOFU
    /// self-consistent — but the value is NOT an OpenSSH `ssh-keygen -lf` fingerprint.
    ///
    /// 升级路径：当 Citadel / NIOSSH 暴露公钥 wire-format 字节后，新增标准
    /// `SHA256:<base64>` 指纹，并对已保存的旧记录提供「重新核验主机密钥」提示；
    /// 在切换前必须双格式并存，绝不能把旧基线静默当作新格式比对。
    static func fingerprint(for publicKey: NIOSSHPublicKey) -> String {
        let representation = String(reflecting: publicKey)
        let digest = SHA256.hash(data: Data(representation.utf8))
        let encoded = Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(encoded)"
    }

    // MARK: - Configuration

    func setConnectionHost(_ host: String, port: Int) {
        lock.lock()
        self.host = host
        self.port = port
        lock.unlock()
    }

    func updateKnownFingerprints(_ fingerprints: [String: String]) {
        lock.lock()
        knownFingerprints = fingerprints
        lock.unlock()
    }

    func updateTrustAllHostKeys(_ trustAll: Bool) {
        lock.lock()
        trustAllHostKeys = trustAll
        lock.unlock()
    }

    func setOnHostKeyDecision(_ callback: ((HostKeyDecision) -> Void)?) {
        lock.lock()
        onHostKeyDecision = callback
        lock.unlock()
    }

    func fingerprintsSnapshot() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return knownFingerprints
    }

    func takePendingDecision() -> HostKeyDecision? {
        lock.lock()
        defer { lock.unlock() }
        let decision = pendingDecision
        pendingDecision = nil
        return decision
    }

    /// Persist a user-approved fingerprint into the trust baseline.
    func remember(host: String, port: Int, fingerprint: String) {
        lock.lock()
        knownFingerprints["\(host):\(port)"] = fingerprint
        pendingDecision = nil
        lock.unlock()
    }

    // MARK: - NIOSSHClientServerAuthenticationDelegate

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        let fingerprint = Self.fingerprint(for: hostKey)

        lock.lock()
        let currentHost = host
        let currentPort = port
        let shouldTrustAll = trustAllHostKeys
        let knownFingerprint = knownFingerprints["\(currentHost):\(currentPort)"]
        let callback = onHostKeyDecision
        lock.unlock()

        // Only the explicit test-connection bypass may skip TOFU.
        if shouldTrustAll {
            validationCompletePromise.succeed(())
            return
        }

        if let knownFingerprint, knownFingerprint == fingerprint {
            validationCompletePromise.succeed(())
            return
        }

        let decision: HostKeyDecision
        if let knownFingerprint {
            decision = .changed(
                host: currentHost,
                port: currentPort,
                previous: knownFingerprint,
                current: fingerprint
            )
        } else {
            decision = .newHost(
                host: currentHost,
                port: currentPort,
                fingerprint: fingerprint
            )
        }

        lock.lock()
        pendingDecision = decision
        lock.unlock()

        if let callback {
            DispatchQueue.main.async { callback(decision) }
        }
        validationCompletePromise.fail(TOFUValidationError.hostKeyPending(decision))
    }
}

// MARK: - Private Key Loader

/// Errors for private key loading.
enum SSHPrivateKeyError: Error, LocalizedError {
    case fileNotFound(String)
    case invalidKeyFormat(String)
    case unsupportedKeyType(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path): return "Private key file not found: \(path)"
        case .invalidKeyFormat(let detail): return "Invalid private key format: \(detail)"
        case .unsupportedKeyType(let type): return "Unsupported key type: \(type)"
        }
    }
}

/// Loads private keys and builds Citadel `SSHAuthenticationMethod` values.
///
/// Citadel 0.12.1 provides two public OpenSSH private-key parsers:
/// `Curve25519.Signing.PrivateKey(sshEd25519:)` and
/// `Insecure.RSA.PrivateKey(sshRsa:)`. Both accept the whole key text and an
/// optional UTF-8 passphrase as `decryptionKey`.
struct SSHPrivateKeyLoader {
    static func loadPrivateKey(
        from privateKeyPath: String,
        passphrase: String?,
        username: String
    ) throws -> SSHAuthenticationMethod {
        guard let contents = try? String(contentsOfFile: privateKeyPath, encoding: .utf8) else {
            throw SSHPrivateKeyError.fileNotFound(privateKeyPath)
        }

        let rawKey = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        let decryptionKey = passphrase?.data(using: .utf8)

        if rawKey.contains("BEGIN OPENSSH PRIVATE KEY") {
            if let key = try? Curve25519.Signing.PrivateKey(sshEd25519: rawKey, decryptionKey: decryptionKey) {
                return SSHAuthenticationMethod.ed25519(username: username, privateKey: key)
            }
            if let key = try? Insecure.RSA.PrivateKey(sshRsa: rawKey, decryptionKey: decryptionKey) {
                return SSHAuthenticationMethod.rsa(username: username, privateKey: key)
            }
            throw SSHPrivateKeyError.unsupportedKeyType(
                "OpenSSH key (ECDSA/DSA, or an encrypted key with an incorrect passphrase)"
            )
        }

        if rawKey.contains("BEGIN RSA PRIVATE KEY") {
            if let key = try? Insecure.RSA.PrivateKey(sshRsa: rawKey, decryptionKey: decryptionKey) {
                return SSHAuthenticationMethod.rsa(username: username, privateKey: key)
            }
            throw SSHPrivateKeyError.unsupportedKeyType("PKCS#1 RSA private key")
        }

        if rawKey.contains("BEGIN EC PRIVATE KEY") {
            throw SSHPrivateKeyError.unsupportedKeyType("SEC1 EC private key")
        }
        if rawKey.contains("BEGIN DSA PRIVATE KEY") {
            throw SSHPrivateKeyError.unsupportedKeyType("DSA private key")
        }
        if rawKey.contains("PRIVATE KEY") {
            throw SSHPrivateKeyError.unsupportedKeyType("PKCS#8 private key")
        }

        throw SSHPrivateKeyError.invalidKeyFormat("Unrecognized key format")
    }
}

// MARK: - Helper Extensions

extension ByteBuffer {
    /// Creates a Data object from the readable bytes of this buffer.
    var data: Data {
        Data(self.readableBytesView)
    }
}
