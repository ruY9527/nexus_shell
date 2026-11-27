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
    var selectedGroupId: UUID?
    var tags: [String] = []
    var notes: String = ""
    var color: String = "#007AFF"

    var isEditing: Bool = false
    var isTesting: Bool = false
    var testResult: TestResult?
    var errorMessage: String?

    enum TestResult {
        case success(String)
        case failure(String)
    }

    /// 编辑时直接持有原托管对象，保存时就地更新，绝不重建游离对象。
    private let existingServer: Server?
    private let modelContext: ModelContext
    /// 打开编辑时的认证方式，用于判断切换认证方式时是否要清理旧凭据
    private var originalAuthMethod: Server.AuthMethod?

    init(server: Server? = nil, modelContext: ModelContext) {
        self.modelContext = modelContext
        self.existingServer = server

        if let server {
            isEditing = true
            name = server.name
            host = server.host
            port = String(server.port)
            username = server.username
            authMethod = server.authMethod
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
                do {
                    if let data = try KeychainService.shared.getPrivateKey(for: server.id) {
                        privateKey = String(data: data, encoding: .utf8) ?? ""
                    }
                } catch {
                    AppLogger.keychain.error("Failed to read private key for \(server.id.uuidString): \(error.localizedDescription)")
                }
            }
        } else {
            // 新建服务器使用设置里的默认端口
            port = UserDefaults.standard.string(forKey: "default_port") ?? "22"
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

    /// 就地更新托管实体（编辑）或新建插入（新增），保留 id / createdAt / lastConnected。
    @discardableResult
    func applyChanges() throws -> Server {
        let target: Server
        if let existingServer {
            target = existingServer
        } else {
            target = Server()
            modelContext.insert(target)
        }

        target.name = name.trimmingCharacters(in: .whitespaces)
        target.host = host.trimmingCharacters(in: .whitespaces)
        target.port = portNumber
        target.username = username.trimmingCharacters(in: .whitespaces)
        target.authMethod = authMethod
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
                do { try keychain.deletePrivateKey(for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to clear old private key: \(error.localizedDescription)")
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
            if !privateKey.isEmpty {
                do { try keychain.savePrivateKey(Data(privateKey.utf8), for: serverId) }
                catch {
                    AppLogger.keychain.error("Failed to save private key: \(error.localizedDescription)")
                    throw error
                }
            }
        }
    }

    /// 供测试连接使用的游离对象（不插入 context），仅携带连接所需字段。
    private func makeDetachedServer() -> Server {
        Server(
            id: existingServer?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            port: portNumber,
            username: username.trimmingCharacters(in: .whitespaces),
            authMethod: authMethod,
            groupId: selectedGroupId,
            tags: tags,
            lastConnected: existingServer?.lastConnected,
            createdAt: existingServer?.createdAt ?? Date(),
            notes: notes,
            color: color
        )
    }

    func testConnection() async {
        isTesting = true
        testResult = nil

        let server = makeDetachedServer()
        let sshService = SSHService()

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
                try await sshService.connect(to: server, password: resolvedPassword)

            case .privateKey:
                let keyContent: String
                if !privateKey.isEmpty {
                    keyContent = privateKey
                } else if let existingServer, let data = try KeychainService.shared.getPrivateKey(for: existingServer.id) {
                    keyContent = String(data: data, encoding: .utf8) ?? ""
                } else {
                    keyContent = ""
                }

                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(server.id.uuidString)_test_key")
                do {
                    try keyContent.write(to: tempURL, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
                    defer {
                        do {
                            try FileManager.default.removeItem(at: tempURL)
                        } catch {
                            AppLogger.ssh.error("Failed to remove temp private key: \(error.localizedDescription)")
                        }
                    }
                    try await sshService.connect(to: server, privateKeyPath: tempURL.path)
                }
            }

            let output = try await sshService.execute("echo 'Connection successful'")
            sshService.disconnect()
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
