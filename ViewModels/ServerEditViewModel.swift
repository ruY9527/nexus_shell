import Foundation
import SwiftData

@MainActor
@Observable
final class ServerEditViewModel {
    var name: String = ""
    var host: String = ""
    var port: String = "22"
    var username: String = ""
    var authMethod: Server.AuthMethod = .password
    var password: String = ""
    var privateKey: String = ""
    /// 加密私钥的 Passphrase，留空表示"不修改"
    var passphrase: String = ""
    var selectedGroupId: UUID?
    /// 可选的跳板机（ProxyJump），保存时会做环路校验
    var selectedJumpHostId: UUID?
    var tags: [String] = []
    var notes: String = ""
    var color: String = "#007AFF"

    var isEditing: Bool = false
    var isTesting: Bool = false
    var testResult: TestResult?
    var errorMessage: String?
    var selectedSSHKeyID: UUID?

    enum TestResult {
        case success(String)
        case failure(String)
    }

    /// 服务器标识：编辑时为原 id，新建时提前生成，便于在保存前做跳板机环路校验。
    let serverID: UUID
    /// 编辑时直接持有原托管对象，保存时就地更新，绝不重建游离对象。
    private let existingServer: Server?
    private let modelContext: ModelContext
    /// 打开编辑时的认证方式，用于判断切换认证方式时是否要清理旧凭据
    private var originalAuthMethod: Server.AuthMethod?

    init(server: Server? = nil, modelContext: ModelContext) {
        self.modelContext = modelContext
        self.existingServer = server
        self.serverID = server?.id ?? UUID()

        if let server {
            isEditing = true
            name = server.name
            host = server.host
            port = String(server.port)
            username = server.username
            authMethod = server.authMethod
            selectedSSHKeyID = server.sshKeyId
            selectedJumpHostId = server.jumpHostId
            selectedGroupId = server.groupId
            tags = server.tags
            notes = server.notes
            color = server.color
            originalAuthMethod = server.authMethod

            // 编辑时从 Keychain 预填已存凭据；留空即表示"不修改"，保存时不会被清空
            switch server.authMethod {
            case .password:
                do {
                    password = try KeychainService.shared.getPassword(for: server.id) ?? ""
                } catch {
                    AppLogger.keychain.error("Failed to read password for \(server.id.uuidString): \(error.localizedDescription)")
                }
            case .privateKey:
                // Vault 私钥永不回显到服务器编辑框；旧版 server.id 私钥保持原编辑体验。
                if server.sshKeyId == nil {
                    do {
                        if let data = try KeychainService.shared.getPrivateKey(for: server.id) {
                            privateKey = String(data: data, encoding: .utf8) ?? ""
                        }
                        passphrase = try KeychainService.shared.getPassphrase(for: server.id) ?? ""
                    } catch {
                        AppLogger.keychain.error("Failed to read private key/passphrase for \(server.id.uuidString): \(error.localizedDescription)")
                    }
                }
            }
        } else {
            // 新建服务器使用设置里的默认端口
            port = UserDefaults.standard.string(forKey: AppDefaults.Keys.defaultPort) ?? "22"
        }
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        portNumber > 0 && portNumber <= 65535
    }

    var portNumber: Int {
        Int(port) ?? 22
    }

    var hasLegacyPrivateKey: Bool {
        guard let existingServer else { return false }
        do {
            return try KeychainService.shared.getPrivateKey(for: existingServer.id) != nil
        } catch {
            AppLogger.keychain.error("Failed to inspect legacy private key: \(error.localizedDescription)")
            return false
        }
    }

    /// 就地更新托管实体（编辑）或新建插入（新增），保留 id / createdAt / lastConnected。
    @discardableResult
    func applyChanges() throws -> Server {
        let target: Server
        if let existingServer {
            target = existingServer
        } else {
            target = Server(id: serverID)
            modelContext.insert(target)
        }

        target.name = name.trimmingCharacters(in: .whitespaces)
        target.host = host.trimmingCharacters(in: .whitespaces)
        target.port = portNumber
        target.username = username.trimmingCharacters(in: .whitespaces)
        target.authMethod = authMethod
        target.sshKeyId = authMethod == .privateKey ? selectedSSHKeyID : nil
        target.jumpHostId = selectedJumpHostId
        target.groupId = selectedGroupId
        target.tags = tags
        target.notes = notes
        target.color = color
        // 刻意不触碰 target.id / target.createdAt / target.lastConnected

        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to save server: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
            throw error
        }
        return target
    }

    /// 凭据留空表示"不修改"，绝不覆盖已有值；切换认证方式时清理另一种凭据。
    func saveCredentials(for serverId: UUID) throws {
        let keychain = KeychainService.shared

        if let original = originalAuthMethod, original != authMethod {
            switch original {
            case .password:
                do { try keychain.deletePassword(for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to clear old password: \(error.localizedDescription)")
                    throw error
                }
            case .privateKey:
                do {
                    try keychain.deletePrivateKey(for: serverId)
                    try keychain.deletePassphrase(for: serverId)
                } catch {
                    AppLogger.keychain.error("Failed to clear old private key/passphrase: \(error.localizedDescription)")
                    throw error
                }
            }
        }

        switch authMethod {
        case .password:
            if !password.isEmpty {
                do { try keychain.savePassword(password, for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to save password: \(error.localizedDescription)")
                    throw error
                }
            }
        case .privateKey:
            // 绑定 Vault 时只保存引用，密钥材料继续由 Key Vault 的 Keychain 项管理。
            guard selectedSSHKeyID == nil else { return }
            if !privateKey.isEmpty {
                do { try keychain.savePrivateKey(Data(privateKey.utf8), for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to save private key: \(error.localizedDescription)")
                    throw error
                }
            }
            // Passphrase 允许独立更新：留空表示保留已存值，不覆盖
            if !passphrase.isEmpty {
                do { try keychain.savePassphrase(passphrase, for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to save passphrase: \(error.localizedDescription)")
                    throw error
                }
            }
        }
    }

    /// 跳板机环路 / 自引用校验；返回 nil 表示可以保存。
    func jumpHostValidationError(candidates: [Server]) -> String? {
        do {
            try JumpHostResolver.validateAssignment(
                serverID: serverID,
                candidateJumpID: selectedJumpHostId,
                nodes: candidates.map(\.jumpNode)
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 供测试连接使用的游离对象（不插入 context），仅携带连接所需字段。
    private func makeDetachedServer() -> Server {
        Server(
            id: serverID,
            name: name.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            port: portNumber,
            username: username.trimmingCharacters(in: .whitespaces),
            authMethod: authMethod,
            sshKeyId: selectedSSHKeyID,
            jumpHostId: selectedJumpHostId,
            groupId: selectedGroupId,
            tags: tags,
            lastConnected: existingServer?.lastConnected,
            createdAt: existingServer?.createdAt ?? Date(),
            notes: notes,
            color: color
        )
    }

    func testConnection(allServers: [Server]) async {
        isTesting = true
        testResult = nil

        let server = makeDetachedServer()
        // 测试连接使用信任全部指纹的临时会话（不写信任基线），避免首次连接被 TOFU 阻断。
        // 注意：仅「测试连接」可跳过 TOFU，正式连接恒为完整校验。
        var testConfig = SSHService.SSHConfig()
        testConfig.trustAllHostKeys = true
        let sshService = SSHService(config: testConfig)
        defer { sshService.disconnect() }

        // 跳板机链路：按当前编辑中的选择实时解析（含环路校验）
        var jumps: [SSHJumpTarget] = []
        var jumpCleanup: (() -> Void)?
        defer { jumpCleanup?() }
        do {
            var nodes = allServers.map(\.jumpNode).filter { $0.id != serverID }
            nodes.append(JumpHostResolver.JumpHostNode(id: serverID, name: name, jumpHostId: selectedJumpHostId))
            let chain = try JumpHostResolver.chain(for: serverID, nodes: nodes)
            if !chain.isEmpty {
                let hopResult = try ServerCredentialBuilder.makeJumps(
                    chain: chain,
                    allServers: allServers,
                    modelContext: modelContext,
                    keyPrefix: "\(serverID.uuidString)_testjump"
                )
                jumps = hopResult.jumps
                jumpCleanup = { hopResult.tempPaths.forEach { TemporaryPrivateKeyFile.cleanup(path: $0) } }
            }
        } catch {
            testResult = .failure(error.localizedDescription)
            isTesting = false
            return
        }

        do {
            switch authMethod {
            case .password:
                let resolvedPassword: String
                if !password.isEmpty {
                    resolvedPassword = password
                } else if let existingServer {
                    // 留空时回退读取 Keychain 中已存密码
                    resolvedPassword = (try KeychainService.shared.getPassword(for: existingServer.id)) ?? ""
                } else {
                    resolvedPassword = ""
                }
                try await sshService.connect(to: server, jumps: jumps, password: resolvedPassword)

            case .privateKey:
                let keyContent: String
                let resolvedPassphrase: String?
                if let selectedSSHKeyID {
                    keyContent = String(data: (try KeychainService.shared.getPrivateKey(for: selectedSSHKeyID)) ?? Data(), encoding: .utf8) ?? ""
                    resolvedPassphrase = try KeychainService.shared.getPassphrase(for: selectedSSHKeyID)
                } else if let existingServer {
                    keyContent = !privateKey.isEmpty
                        ? privateKey
                        : (String(data: (try KeychainService.shared.getPrivateKey(for: existingServer.id)) ?? Data(), encoding: .utf8) ?? "")
                    resolvedPassphrase = !passphrase.isEmpty
                        ? passphrase
                        : (try KeychainService.shared.getPassphrase(for: existingServer.id))
                } else {
                    keyContent = privateKey
                    resolvedPassphrase = passphrase.isEmpty ? nil : passphrase
                }

                do {
                    let path = try TemporaryPrivateKeyFile.create(Data(keyContent.utf8), prefix: "\(server.id.uuidString)_test")
                    defer { TemporaryPrivateKeyFile.cleanup(path: path) }
                    try await sshService.connect(to: server, jumps: jumps, privateKeyPath: path, passphrase: resolvedPassphrase)
                }
            }

            let output = try await sshService.execute("echo 'Connection successful'")
            testResult = .success(String(localized: "Connected! Response: \(output.trimmingCharacters(in: .whitespacesAndNewlines))", comment: "Test connection success"))
        } catch {
            AppLogger.ssh.error("Test connection failed: \(error.localizedDescription)")
            testResult = .failure(error.localizedDescription)
        }

        isTesting = false
    }

    func addTag(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && !tags.contains(trimmed) {
            tags.append(trimmed)
        }
    }

    func removeTag(_ tag: String) {
        tags.removeAll { $0 == tag }
    }
}
