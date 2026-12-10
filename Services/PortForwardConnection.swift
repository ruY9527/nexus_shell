import Foundation
import Citadel
import NIOCore
import NIOSSH

enum PortForwardError: LocalizedError, Equatable {
    case hostKeyNotTrusted(String)
    case connectionFailed(String)
    case bindFailed(String)
    case invalidRule(String)

    var errorDescription: String? {
        switch self {
        case .hostKeyNotTrusted(let endpoint):
            return String(
                localized: "Host key for \(endpoint) is not trusted yet. Open a terminal session once to confirm it.",
                comment: "Port forward host key error"
            )
        case .connectionFailed(let message):
            return String(localized: "Tunnel connection failed: \(message)", comment: "Port forward connection error")
        case .bindFailed(let message):
            return String(localized: "Could not open the tunnel: \(message)", comment: "Port forward bind error")
        case .invalidRule(let message):
            return message
        }
    }
}

/// 建立隧道所需的凭据快照（临时私钥路径由调用方用 `TemporaryPrivateKeyFile` 创建与清理）。
struct PortForwardCredentials: Sendable {
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
    let knownFingerprints: [String: String]
    /// 跳板机链路，按「最外层 → 最靠近目标」排序；空数组表示直连。
    let jumps: [SSHJumpTarget]
}

/// 一条已经建立的隧道 SSH 会话（可能包含跳板机第一跳）。
final class PortForwardSession: @unchecked Sendable {
    let client: SSHClient
    let jumpClients: [SSHClient]

    init(client: SSHClient, jumpClients: [SSHClient]) {
        self.client = client
        self.jumpClients = jumpClients
    }

    func close() async {
        try? await client.close()
        for hop in jumpClients {
            try? await hop.close()
        }
    }
}

/// 隧道专用连接构建：两跳均执行完整 TOFU 校验，绝不使用 `acceptAnything`。
enum PortForwardConnection {
    static func open(
        connection: SSHConnectionTarget,
        credentials: PortForwardCredentials,
        connectTimeout: TimeInterval = 10
    ) async throws -> PortForwardSession {
        let validator = makeValidator(host: connection.host, port: connection.port, fingerprints: credentials.knownFingerprints)
        let authMethod = try makeAuthMethod(
            password: credentials.password,
            privateKeyPath: credentials.privateKeyPath,
            passphrase: credentials.passphrase,
            username: connection.username
        )

        var settings = SSHClientSettings(
            host: connection.host,
            port: connection.port,
            authenticationMethod: { authMethod },
            hostKeyValidator: .custom(validator)
        )
        settings.connectTimeout = TimeAmount.seconds(Int64(max(connectTimeout, 1)))

        var hopValidators: [TOFUHostKeyValidator] = []
        var openedJumps: [SSHClient] = []
        do {
            let client: SSHClient
            if credentials.jumps.isEmpty {
                client = try await SSHClient.connect(to: settings)
            } else {
                var current: SSHClient?
                for hop in credentials.jumps {
                    let hopValidator = makeValidator(
                        host: hop.connection.host,
                        port: hop.connection.port,
                        fingerprints: credentials.knownFingerprints
                    )
                    hopValidators.append(hopValidator)
                    let hopAuth = try makeAuthMethod(
                        password: hop.password,
                        privateKeyPath: hop.privateKeyPath,
                        passphrase: hop.passphrase,
                        username: hop.connection.username
                    )
                    var hopSettings = SSHClientSettings(
                        host: hop.connection.host,
                        port: hop.connection.port,
                        authenticationMethod: { hopAuth },
                        hostKeyValidator: .custom(hopValidator)
                    )
                    hopSettings.connectTimeout = settings.connectTimeout

                    let next: SSHClient
                    if let current {
                        next = try await current.jump(to: hopSettings)
                    } else {
                        next = try await SSHClient.connect(to: hopSettings)
                    }
                    openedJumps.append(next)
                    current = next
                }
                guard let nearest = current else {
                    throw PortForwardError.connectionFailed("empty jump chain")
                }
                client = try await nearest.jump(to: settings)
            }
            return PortForwardSession(client: client, jumpClients: openedJumps)
        } catch {
            for hop in openedJumps { try? await hop.close() }
            let pending = validator.takePendingDecision()
                ?? hopValidators.compactMap { $0.takePendingDecision() }.first
            if let pending {
                let endpoint: String
                switch pending {
                case .newHost(let host, let port, _), .changed(let host, let port, _, _):
                    endpoint = "\(host):\(port)"
                }
                throw PortForwardError.hostKeyNotTrusted(endpoint)
            }
            if error is TOFUValidationError {
                throw PortForwardError.hostKeyNotTrusted("\(connection.host):\(connection.port)")
            }
            throw PortForwardError.connectionFailed(error.localizedDescription)
        }
    }

    private static func makeValidator(
        host: String,
        port: Int,
        fingerprints: [String: String]
    ) -> TOFUHostKeyValidator {
        let validator = TOFUHostKeyValidator()
        validator.updateKnownFingerprints(fingerprints)
        validator.setConnectionHost(host, port: port)
        validator.updateTrustAllHostKeys(false)
        return validator
    }

    private static func makeAuthMethod(
        password: String?,
        privateKeyPath: String?,
        passphrase: String?,
        username: String
    ) throws -> SSHAuthenticationMethod {
        if let privateKeyPath {
            return try SSHPrivateKeyLoader.loadPrivateKey(
                from: privateKeyPath,
                passphrase: passphrase,
                username: username
            )
        }
        if let password {
            return .passwordBased(username: username, password: password)
        }
        throw PortForwardError.connectionFailed(String(localized: "No credentials provided", comment: "SSH auth error"))
    }
}
