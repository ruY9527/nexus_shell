import Foundation
import Citadel
import NIOCore
import NIOSSH

// MARK: - 建链：认证方式与逐跳跳板机

extension SSHService {

    /// 构造认证方式：私钥优先，其次密码；两者都没有直接拒绝。
    func makeAuthMethod(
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
        throw SSHError.authenticationFailed(String(localized: "No credentials provided", comment: "SSH auth error"))
    }

    /// 建立 SSH 连接并进行认证（可选经跳板机）。
    func performConnect(_ params: ConnectionParams) async throws {
        // TOFU 配置：目标地址在鉴权回调里拿不到，连接前注入。
        validator.setConnectionHost(params.host, port: params.port)
        validator.updateTrustAllHostKeys(config.trustAllHostKeys)
        validator.setOnHostKeyDecision(onHostKeyDecision)

        let authMethod = try makeAuthMethod(
            password: params.password,
            privateKeyPath: params.privateKeyPath,
            passphrase: params.passphrase,
            username: params.username
        )

        // Citadel 0.12.1: init 只有四个标签；connectTimeout 是初始化后可写属性。
        var settings = SSHClientSettings(
            host: params.host,
            port: params.port,
            authenticationMethod: { authMethod },
            hostKeyValidator: .custom(validator)
        )
        settings.connectTimeout = TimeAmount.seconds(Int64(config.connectionTimeout))

        // 跳板机链路：由最外层向内逐跳 jump(to:)，每一跳都使用独立的 TOFU 校验器。
        // 目标服务器仍由主 validator 完成最后一跳的 TOFU 校验。
        var hopValidators: [TOFUHostKeyValidator] = []
        var openedJumps: [SSHClient] = []
        do {
            let connectedClient: SSHClient
            if params.jumps.isEmpty {
                connectedClient = try await SSHClient.connect(to: settings)
            } else {
                var current: SSHClient?
                for hop in params.jumps {
                    let hopValidator = TOFUHostKeyValidator()
                    hopValidator.updateKnownFingerprints(validator.fingerprintsSnapshot())
                    hopValidator.setConnectionHost(hop.connection.host, port: hop.connection.port)
                    hopValidator.updateTrustAllHostKeys(config.trustAllHostKeys)
                    hopValidator.setOnHostKeyDecision(onHostKeyDecision)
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

                    let client: SSHClient
                    if let current {
                        client = try await current.jump(to: hopSettings)
                    } else {
                        client = try await SSHClient.connect(to: hopSettings)
                    }
                    openedJumps.append(client)
                    current = client
                }
                guard let nearest = current else { throw SSHError.invalidConfiguration }
                // 最后一跳：经最近的跳板机连到目标服务器
                connectedClient = try await nearest.jump(to: settings)
            }

            connectionLock.lock()
            self.client = connectedClient
            self.jumpClients = openedJumps
            // 新连接已就绪，后续断开视为意外断开（旧连接的抑制标志到此结束）。
            self.isIntentionalDisconnect = false
            connectionLock.unlock()

            // onDisconnect 是 @Sendable () -> Void，无参数。
            // 仅当断开的正是当前 client 时才处理，避免旧连接的延迟回调干扰新会话。
            connectedClient.onDisconnect { [weak self] in
                guard let self else { return }
                self.connectionLock.lock()
                let isCurrent = self.client === connectedClient
                self.connectionLock.unlock()
                if isCurrent {
                    self.handleUnexpectedDisconnect()
                }
            }
            // 任一跳断开都意味着整条链路失效
            for hop in openedJumps {
                hop.onDisconnect { [weak self] in
                    guard let self else { return }
                    self.connectionLock.lock()
                    let stillLinked = self.jumpClients.contains { $0 === hop }
                    self.connectionLock.unlock()
                    if stillLinked {
                        self.handleUnexpectedDisconnect()
                    }
                }
            }
        } catch {
            for hop in openedJumps { try? await hop.close() }
            let pending = validator.takePendingDecision()
                ?? hopValidators.compactMap { $0.takePendingDecision() }.first
            if let pending {
                storeHostKeyDecision(pending)
                throw SSHError.hostKeyPending
            }
            if error is TOFUValidationError {
                throw SSHError.hostKeyPending
            }
            let message = error.localizedDescription
            let lowered = message.lowercased()
            if lowered.contains("timeout") || lowered.contains("timed out") {
                throw SSHError.timeout
            }
            if lowered.contains("auth") || lowered.contains("password") || lowered.contains("permission denied") {
                throw SSHError.authenticationFailed(message)
            }
            throw SSHError.connectionFailed(message)
        }
    }
}
