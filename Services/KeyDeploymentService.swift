import Foundation

enum KeyDeploymentError: LocalizedError {
    case invalidPublicKey
    case notConnected
    case hostKeyPending
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPublicKey:
            return String(localized: "Public key must be a single valid OpenSSH line")
        case .notConnected:
            return String(localized: "Not connected to server")
        case .hostKeyPending:
            return String(localized: "Waiting for host key confirmation")
        case .commandFailed(let reason):
            return String(localized: "Key deployment failed: \(reason)")
        }
    }
}

/// 复用 SSHService（TOFU 强制开启）把公钥安全追加到远端 authorized_keys。
final class KeyDeploymentService: @unchecked Sendable {
    private let sshService = SSHService()
    var onHostKeyDecision: ((HostKeyDecision) -> Void)?

    init() {
        sshService.onHostKeyDecision = { [weak self] decision in
            self?.onHostKeyDecision?(decision)
        }
    }

    func configureKnownHosts(_ entries: [(host: String, port: Int, fingerprint: String)]) {
        sshService.configureKnownHosts(entries)
    }

    func rememberFingerprint(host: String, port: Int, fingerprint: String) {
        sshService.rememberFingerprint(host: host, port: port, fingerprint: fingerprint)
    }

    /// 严格校验公钥：单行、合法 Ed25519 wire format、注释仅含安全字符。
    /// 校验通过后才能拼入远端 shell 命令，杜绝引号/换行/分号等注入。
    static func validatedPublicKey(_ value: String) throws -> String {
        let parsed = try SSHKeyGenerator.parsedPublicKey(value)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._@+-")
        guard parsed.comment.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw KeyDeploymentError.invalidPublicKey
        }
        let canonical = "ssh-ed25519 \(parsed.wire.base64EncodedString()) \(parsed.comment)"
        guard SSHKeyGenerator.isValidOpenSSHPublicKey(canonical) else {
            throw KeyDeploymentError.invalidPublicKey
        }
        return canonical
    }

    func deploy(
        publicKey: String,
        to server: Server,
        password: String?,
        privateKeyData: Data?,
        passphrase: String?
    ) async throws {
        let safeKey = try Self.validatedPublicKey(publicKey)
        let literal = "'\(safeKey)'"
        let command = "mkdir -p -m 700 ~/.ssh && chmod 700 ~/.ssh && "
            + "{ touch ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; "
            + "grep -Fqx -- \(literal) ~/.ssh/authorized_keys || "
            + "printf '%s\\n' \(literal) >> ~/.ssh/authorized_keys; }"

        do {
            if let privateKeyData {
                try await TemporaryPrivateKeyFile.withKeyData(
                    privateKeyData,
                    prefix: "deploy_\(server.id.uuidString)"
                ) { path in
                    try await sshService.connect(
                        to: server, password: password,
                        privateKeyPath: path, passphrase: passphrase
                    )
                }
            } else if let password {
                try await sshService.connect(to: server, password: password)
            } else {
                throw KeyDeploymentError.notConnected
            }
        } catch let error as SSHError where error == .hostKeyPending {
            throw KeyDeploymentError.hostKeyPending
        } catch {
            throw KeyDeploymentError.commandFailed(error.localizedDescription)
        }

        defer { sshService.disconnect() }
        do {
            _ = try await sshService.execute(command)
        } catch let error as SSHError where error == .hostKeyPending {
            throw KeyDeploymentError.hostKeyPending
        } catch {
            throw KeyDeploymentError.commandFailed(error.localizedDescription)
        }
    }
}
