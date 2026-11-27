import Foundation
import SwiftData

final class CommandHistoryService {
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func saveCommand(_ command: String, serverId: UUID, output: String = "", exitCode: Int? = nil, duration: TimeInterval = 0) {
        let history = CommandHistory(
            serverId: serverId,
            command: command,
            output: output,
            exitCode: exitCode,
            duration: duration
        )
        modelContext.insert(history)
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to save command history: \(error.localizedDescription)")
        }
    }

    func getRecentCommands(for serverId: UUID, limit: Int = 50) -> [CommandHistory] {
        let descriptor = CommandHistory.recentCommands(for: serverId, limit: limit)
        do {
            return try modelContext.fetch(descriptor)
        } catch {
            AppLogger.database.error("Failed to fetch recent commands: \(error.localizedDescription)")
            return []
        }
    }

    func getAllCommands(limit: Int = 200) -> [CommandHistory] {
        var descriptor = FetchDescriptor<CommandHistory>(
            sortBy: [SortDescriptor(\.executedAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        do {
            return try modelContext.fetch(descriptor)
        } catch {
            AppLogger.database.error("Failed to fetch all commands: \(error.localizedDescription)")
            return []
        }
    }

    func searchCommands(_ query: String) -> [CommandHistory] {
        let descriptor = FetchDescriptor<CommandHistory>(
            predicate: #Predicate { $0.command.contains(query) },
            sortBy: [SortDescriptor(\.executedAt, order: .reverse)]
        )
        do {
            return try modelContext.fetch(descriptor)
        } catch {
            AppLogger.database.error("Failed to search commands: \(error.localizedDescription)")
            return []
        }
    }

    func clearHistory(for serverId: UUID? = nil) {
        do {
            if let serverId {
                let descriptor = FetchDescriptor<CommandHistory>(
                    predicate: #Predicate { $0.serverId == serverId }
                )
                let items = try modelContext.fetch(descriptor)
                items.forEach { modelContext.delete($0) }
            } else {
                try modelContext.delete(model: CommandHistory.self)
            }
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to clear command history: \(error.localizedDescription)")
        }
    }

    /// 删除指定服务器上匹配某条命令的所有历史记录（用于历史弹窗单条删除）。
    func deleteCommand(_ command: String, serverId: UUID) {
        do {
            let descriptor = FetchDescriptor<CommandHistory>(
                predicate: #Predicate { $0.serverId == serverId && $0.command == command }
            )
            let items = try modelContext.fetch(descriptor)
            items.forEach { modelContext.delete($0) }
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to delete command history item: \(error.localizedDescription)")
        }
    }

    func getUniqueCommands(for serverId: UUID, limit: Int = 20) -> [String] {
        let commands = getRecentCommands(for: serverId, limit: 200)
        var seen = Set<String>()
        var unique: [String] = []

        for history in commands {
            if !seen.contains(history.command) {
                seen.insert(history.command)
                unique.append(history.command)
            }
            if unique.count >= limit { break }
        }

        return unique
    }
}
