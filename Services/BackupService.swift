import Foundation
import SwiftData

/// 备份导出/导入。默认导出为脱敏 JSON（不含密码、私钥、passphrase）。
@MainActor
enum BackupService {

    static func export(servers: [Server],
                       quickCommands: [QuickCommand],
                       portForwardRules: [PortForwardRule] = [],
                       defaults: UserDefaults = .standard) throws -> Data {
        let envelope = BackupEnvelope(
            exportedAt: Date(),
            servers: servers.map(ServerBackup.init),
            quickCommands: quickCommands.map(QuickCommandBackup.init),
            portForwardRules: portForwardRules.map(PortForwardRuleBackup.init),
            settings: .current(defaults: defaults)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    @discardableResult
    static func importBackup(from data: Data,
                             modelContext: ModelContext,
                             defaults: UserDefaults = .standard) throws -> BackupImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(BackupEnvelope.self, from: data)
        guard BackupEnvelope.supportedVersions.contains(envelope.schemaVersion) else {
            throw BackupError.unsupportedVersion(envelope.schemaVersion)
        }
        try envelope.servers.forEach { try $0.validate() }
        try envelope.portForwardRules.forEach { try $0.validate() }

        let existingServers = try modelContext.fetch(FetchDescriptor<Server>())
        let existingCommands = try modelContext.fetch(FetchDescriptor<QuickCommand>())
        let existingRules = try modelContext.fetch(FetchDescriptor<PortForwardRule>())
        let serversByID = Dictionary(existingServers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let commandsByID = Dictionary(existingCommands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rulesByID = Dictionary(existingRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var insertedServers = 0, updatedServers = 0
        var insertedCommands = 0, updatedCommands = 0
        var insertedRules = 0, updatedRules = 0

        // 已知服务器集合（含导入过程中新增的），用于消解 jumpHostId 的悬空引用。
        var knownServerIDs = Set(serversByID.keys)

        for backup in envelope.servers {
            // 跳板机引用只在目标确实存在时保留，避免导入后出现指向不存在主机的链路。
            let resolvedJumpHost = backup.jumpHostId.flatMap { knownServerIDs.contains($0) ? $0 : nil }
            if let server = serversByID[backup.id] {
                server.name = backup.name; server.host = backup.host; server.port = backup.port
                server.username = backup.username; server.authMethod = backup.authMethod
                server.sshKeyId = backup.sshKeyId
                server.jumpHostId = resolvedJumpHost
                server.groupId = backup.groupId; server.tags = backup.tags
                server.lastConnected = backup.lastConnected; server.createdAt = backup.createdAt
                server.notes = backup.notes; server.color = backup.color
                updatedServers += 1
            } else {
                modelContext.insert(Server(id: backup.id, name: backup.name, host: backup.host, port: backup.port,
                                           username: backup.username, authMethod: backup.authMethod,
                                           sshKeyId: backup.sshKeyId, jumpHostId: resolvedJumpHost,
                                           groupId: backup.groupId,
                                           tags: backup.tags, lastConnected: backup.lastConnected, createdAt: backup.createdAt,
                                           notes: backup.notes, color: backup.color))
                insertedServers += 1
                knownServerIDs.insert(backup.id)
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

        for backup in envelope.portForwardRules {
            // 服务器不存在的规则直接跳过（不做隐式新建服务器）。
            guard knownServerIDs.contains(backup.serverId) else {
                AppLogger.database.info("Skipped port forward rule with unknown server: \(backup.id.uuidString, privacy: .public)")
                continue
            }
            if let rule = rulesByID[backup.id] {
                rule.serverId = backup.serverId; rule.name = backup.name; rule.direction = backup.direction
                rule.bindHost = backup.bindHost; rule.bindPort = backup.bindPort
                rule.targetHost = backup.targetHost; rule.targetPort = backup.targetPort
                rule.autoStart = backup.autoStart; rule.createdAt = backup.createdAt
                updatedRules += 1
            } else {
                modelContext.insert(PortForwardRule(id: backup.id, serverId: backup.serverId, name: backup.name,
                                                    direction: backup.direction, bindHost: backup.bindHost,
                                                    bindPort: backup.bindPort, targetHost: backup.targetHost,
                                                    targetPort: backup.targetPort, autoStart: backup.autoStart,
                                                    createdAt: backup.createdAt))
                insertedRules += 1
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
                                   insertedCommands: insertedCommands, updatedCommands: updatedCommands,
                                   insertedRules: insertedRules, updatedRules: updatedRules)
    }
}
