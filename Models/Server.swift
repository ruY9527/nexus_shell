import Foundation
import SwiftData

@Model
final class Server: Identifiable, Codable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var authMethod: AuthMethod
    /// Key Vault 绑定；nil 表示继续使用 server.id 对应的旧版 Keychain 私钥。
    var sshKeyId: UUID?
    /// 可选的跳板机（ProxyJump）。引用另一台 `Server.id`，两跳均需通过 TOFU 校验。
    var jumpHostId: UUID?
    var groupId: UUID?
    var tags: [String]
    var lastConnected: Date?
    var createdAt: Date
    var notes: String
    var color: String

    enum AuthMethod: String, Codable, CaseIterable, Sendable {
        case password
        case privateKey
    }

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, authMethod, sshKeyId, jumpHostId, groupId, tags
        case lastConnected, createdAt, notes, color
    }

    init(
        id: UUID = UUID(),
        name: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "",
        authMethod: AuthMethod = .password,
        sshKeyId: UUID? = nil,
        jumpHostId: UUID? = nil,
        groupId: UUID? = nil,
        tags: [String] = [],
        lastConnected: Date? = nil,
        createdAt: Date = Date(),
        notes: String = "",
        color: String = "#007AFF"
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.sshKeyId = sshKeyId
        self.jumpHostId = jumpHostId
        self.groupId = groupId
        self.tags = tags
        self.lastConnected = lastConnected
        self.createdAt = createdAt
        self.notes = notes
        self.color = color
    }

    required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        authMethod = try container.decode(AuthMethod.self, forKey: .authMethod)
        sshKeyId = try container.decodeIfPresent(UUID.self, forKey: .sshKeyId)
        // 旧版 JSON 没有 jumpHostId，必须保持向下兼容
        jumpHostId = try container.decodeIfPresent(UUID.self, forKey: .jumpHostId)
        groupId = try container.decodeIfPresent(UUID.self, forKey: .groupId)
        tags = try container.decode([String].self, forKey: .tags)
        lastConnected = try container.decodeIfPresent(Date.self, forKey: .lastConnected)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        notes = try container.decode(String.self, forKey: .notes)
        color = try container.decode(String.self, forKey: .color)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(username, forKey: .username)
        try container.encode(authMethod, forKey: .authMethod)
        try container.encodeIfPresent(sshKeyId, forKey: .sshKeyId)
        try container.encodeIfPresent(jumpHostId, forKey: .jumpHostId)
        try container.encodeIfPresent(groupId, forKey: .groupId)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(lastConnected, forKey: .lastConnected)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(notes, forKey: .notes)
        try container.encode(color, forKey: .color)
    }
}

extension Server {
    var displayAddress: String {
        "\(username)@\(host):\(port)"
    }

    var isValid: Bool {
        !name.isEmpty && !host.isEmpty && !username.isEmpty && port > 0 && port <= 65535
    }

    /// 新绑定读取 Vault key id；旧数据没有 sshKeyId 时回退 server.id。
    var privateKeyCredentialID: UUID {
        sshKeyId ?? id
    }

    static var preview: Server {
        Server(
            name: "Production Server",
            host: "192.168.1.100",
            port: 22,
            username: "admin",
            authMethod: .password
        )
    }
}
