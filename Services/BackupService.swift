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
    var groupId: UUID?
    var tags: [String]
    var lastConnected: Date?
    var createdAt: Date
    var notes: String
    var color: String

    init(server: Server) {
        id = server.id; name = server.name; host = server.host; port = server.port
        username = server.username; authMethod = server.authMethod; sshKeyId = server.sshKeyId; groupId = server.groupId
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

struct BackupEnvelope: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var schemaVersion: Int
    var exportedAt: Date
    var servers: [ServerBackup]
    var quickCommands: [QuickCommandBackup]
    var settings: BackupSettings
}

struct BackupImportSummary: Equatable, Sendable {
    let insertedServers: Int
    let updatedServers: Int
    let insertedCommands: Int
    let updatedCommands: Int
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

@MainActor
enum BackupService {
    static func export(servers: [Server], quickCommands: [QuickCommand], defaults: UserDefaults = .standard) throws -> Data {
        let envelope = BackupEnvelope(
            schemaVersion: BackupEnvelope.currentVersion,
            exportedAt: Date(),
            servers: servers.map(ServerBackup.init),
            quickCommands: quickCommands.map(QuickCommandBackup.init),
            settings: .current(defaults: defaults)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    @discardableResult
    static func importBackup(from data: Data, modelContext: ModelContext, defaults: UserDefaults = .standard) throws -> BackupImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(BackupEnvelope.self, from: data)
        guard envelope.schemaVersion == BackupEnvelope.currentVersion else {
            throw BackupError.unsupportedVersion(envelope.schemaVersion)
        }
        try envelope.servers.forEach { try $0.validate() }

        let existingServers = try modelContext.fetch(FetchDescriptor<Server>())
        let existingCommands = try modelContext.fetch(FetchDescriptor<QuickCommand>())
        let serversByID = Dictionary(existingServers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let commandsByID = Dictionary(existingCommands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var insertedServers = 0, updatedServers = 0, insertedCommands = 0, updatedCommands = 0

        for backup in envelope.servers {
            if let server = serversByID[backup.id] {
                server.name = backup.name; server.host = backup.host; server.port = backup.port
                server.username = backup.username; server.authMethod = backup.authMethod
                server.sshKeyId = backup.sshKeyId
                server.groupId = backup.groupId; server.tags = backup.tags
                server.lastConnected = backup.lastConnected; server.createdAt = backup.createdAt
                server.notes = backup.notes; server.color = backup.color
                updatedServers += 1
            } else {
                modelContext.insert(Server(id: backup.id, name: backup.name, host: backup.host, port: backup.port,
                                           username: backup.username, authMethod: backup.authMethod, sshKeyId: backup.sshKeyId, groupId: backup.groupId,
                                           tags: backup.tags, lastConnected: backup.lastConnected, createdAt: backup.createdAt,
                                           notes: backup.notes, color: backup.color))
                insertedServers += 1
            }
        }
        for backup in envelope.quickCommands {
            if let command = commandsByID[backup.id] {
                command.name = backup.name; command.command = backup.command; command.icon = backup.icon
                command.category = backup.category; command.sortOrder = backup.sortOrder
                command.isGlobal = backup.isGlobal
                updatedCommands += 1
            } else {
                modelContext.insert(QuickCommand(id: backup.id, name: backup.name, command: backup.command,
                                                 icon: backup.icon, category: backup.category, sortOrder: backup.sortOrder,
                                                 isGlobal: backup.isGlobal))
                insertedCommands += 1
            }
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            AppLogger.database.error("Backup import failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        envelope.settings.apply(defaults: defaults)
        return BackupImportSummary(insertedServers: insertedServers, updatedServers: updatedServers,
                                   insertedCommands: insertedCommands, updatedCommands: updatedCommands)
    }
}
