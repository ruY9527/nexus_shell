import Foundation
import SwiftData

struct BackupSettings: Codable, Equatable, Sendable {
    var autoLockTimeout: Double
    var defaultPort: String
    var sshConnectionTimeout: Double
    var sshCommandTimeout: Double
    var terminalFontSize: Double
    var terminalFontName: String
    var colorScheme: String
    var hapticFeedback: Bool
    var language: String

    static func current(defaults: UserDefaults = .standard) -> BackupSettings {
        BackupSettings(
            autoLockTimeout: defaults.double(forKey: AppDefaults.Keys.autoLockTimeout),
            defaultPort: defaults.string(forKey: AppDefaults.Keys.defaultPort) ?? "22",
            sshConnectionTimeout: defaults.double(forKey: AppDefaults.Keys.sshConnectionTimeout),
            sshCommandTimeout: defaults.double(forKey: AppDefaults.Keys.sshCommandTimeout),
            terminalFontSize: defaults.double(forKey: AppDefaults.Keys.terminalFontSize),
            terminalFontName: defaults.string(forKey: AppDefaults.Keys.terminalFontName) ?? "Menlo",
            colorScheme: defaults.string(forKey: AppDefaults.Keys.colorScheme) ?? "System",
            hapticFeedback: defaults.bool(forKey: AppDefaults.Keys.hapticFeedback),
            language: defaults.string(forKey: AppDefaults.Keys.appLanguage) ?? "System"
        )
    }

    func apply(defaults: UserDefaults = .standard) {
        defaults.set(autoLockTimeout, forKey: AppDefaults.Keys.autoLockTimeout)
        defaults.set(defaultPort, forKey: AppDefaults.Keys.defaultPort)
        defaults.set(sshConnectionTimeout, forKey: AppDefaults.Keys.sshConnectionTimeout)
        defaults.set(sshCommandTimeout, forKey: AppDefaults.Keys.sshCommandTimeout)
        defaults.set(terminalFontSize, forKey: AppDefaults.Keys.terminalFontSize)
        defaults.set(terminalFontName, forKey: AppDefaults.Keys.terminalFontName)
        defaults.set(colorScheme, forKey: AppDefaults.Keys.colorScheme)
        defaults.set(hapticFeedback, forKey: AppDefaults.Keys.hapticFeedback)
        defaults.set(language, forKey: AppDefaults.Keys.appLanguage)
    }
}

struct ServerBackup: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var authMethod: Server.AuthMethod
    /// 仅备份非敏感引用，不导出对应私钥或 passphrase。
    var sshKeyId: UUID?
    /// 跳板机引用（schemaVersion 1 的备份没有该字段，解码时为 nil）。
    var jumpHostId: UUID?
    var groupId: UUID?
    var tags: [String]
    var lastConnected: Date?
    var createdAt: Date
    var notes: String
    var color: String

    init(server: Server) {
        id = server.id; name = server.name; host = server.host; port = server.port
        username = server.username; authMethod = server.authMethod; sshKeyId = server.sshKeyId
        jumpHostId = server.jumpHostId
        groupId = server.groupId
        tags = server.tags; lastConnected = server.lastConnected; createdAt = server.createdAt
        notes = server.notes; color = server.color
    }

    func validate() throws {
        guard !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...65535).contains(port) else { throw BackupError.invalidServer(name) }
    }
}

struct QuickCommandBackup: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var command: String
    var icon: String
    var category: String
    var sortOrder: Int
    var isGlobal: Bool

    init(command: QuickCommand) {
        id = command.id; name = command.name; self.command = command.command
        icon = command.icon; category = command.category; sortOrder = command.sortOrder
        isGlobal = command.isGlobal
    }
}

/// 端口转发规则备份（schemaVersion 2 新增）。规则本身不含凭据。
struct PortForwardRuleBackup: Codable, Equatable, Sendable {
    var id: UUID
    var serverId: UUID
    var name: String
    var direction: PortForwardDirection
    var bindHost: String
    var bindPort: Int
    var targetHost: String
    var targetPort: Int
    var autoStart: Bool
    var createdAt: Date

    init(rule: PortForwardRule) {
        id = rule.id; serverId = rule.serverId; name = rule.name; direction = rule.direction
        bindHost = rule.bindHost; bindPort = rule.bindPort
        targetHost = rule.targetHost; targetPort = rule.targetPort
        autoStart = rule.autoStart; createdAt = rule.createdAt
    }

    func validate() throws {
        guard (1...65535).contains(bindPort), (1...65535).contains(targetPort),
              !targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BackupError.invalidServer(name)
        }
    }
}

struct BackupEnvelope: Codable, Equatable, Sendable {
    /// 版本历史：v1 = servers(MVP) + quickCommands + settings；v2 = 增加 jumpHostId 与 portForwardRules。
    static let currentVersion = 2
    /// 可导入的历史版本区间——旧备份必须能无损升级，不能因为新增字段就拒绝。
    static let supportedVersions = 1...currentVersion

    var schemaVersion: Int
    var exportedAt: Date
    var servers: [ServerBackup]
    var quickCommands: [QuickCommandBackup]
    var portForwardRules: [PortForwardRuleBackup]
    var settings: BackupSettings

    init(schemaVersion: Int = BackupEnvelope.currentVersion,
         exportedAt: Date,
         servers: [ServerBackup],
         quickCommands: [QuickCommandBackup],
         portForwardRules: [PortForwardRuleBackup] = [],
         settings: BackupSettings) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.servers = servers
        self.quickCommands = quickCommands
        self.portForwardRules = portForwardRules
        self.settings = settings
    }

    /// 手写解码：v1 备份没有 `portForwardRules`，必须用 decodeIfPresent 兜底为空数组，
    /// 否则老用户导入会直接失败。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        servers = try container.decodeIfPresent([ServerBackup].self, forKey: .servers) ?? []
        quickCommands = try container.decodeIfPresent([QuickCommandBackup].self, forKey: .quickCommands) ?? []
        portForwardRules = try container.decodeIfPresent([PortForwardRuleBackup].self, forKey: .portForwardRules) ?? []
        settings = try container.decode(BackupSettings.self, forKey: .settings)
    }
}

struct BackupImportSummary: Equatable, Sendable {
    let insertedServers: Int
    let updatedServers: Int
    let insertedCommands: Int
    let updatedCommands: Int
    var insertedRules: Int = 0
    var updatedRules: Int = 0
}

enum BackupError: LocalizedError, Equatable {
    case unsupportedVersion(Int)
    case invalidServer(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return String(localized: "Unsupported backup version \(version)", comment: "Backup version error")
        case .invalidServer(let name):
            return String(localized: "Invalid server in backup: \(name)", comment: "Invalid backup server")
        }
    }
}
