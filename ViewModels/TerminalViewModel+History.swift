import Foundation
import SwiftData

/// 历史命令、快捷命令与主题字体同步。
@MainActor
extension TerminalViewModel {
    /// 只生成建议，不在此处发送命令。历史优先，其次为 Quick Commands 与常用命令。
    var commandSuggestions: [String] {
        commandCompletionService.suggestions(
            for: currentInput,
            history: recentCommands,
            quickCommands: quickCommands
        )
    }

    var recentCommands: [String] {
        if let historyService {
            return historyService.getUniqueCommands(for: server.id, limit: 50)
        }
        return commandHistory.reversed()
    }

    /// 删除历史中的单条命令（含所有重复项）
    func deleteHistoryCommand(_ command: String) {
        historyService?.deleteCommand(command, serverId: server.id)
        commandHistory.removeAll { $0 == command }
    }

    var quickCommands: [QuickCommand] {
        guard let modelContext else { return QuickCommand.defaultCommands }
        let descriptor = FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)])
        do {
            let saved = try modelContext.fetch(descriptor)
            return saved.isEmpty ? QuickCommand.defaultCommands : saved
        } catch {
            AppLogger.database.error("Failed to fetch quick commands: \(error.localizedDescription)")
            return QuickCommand.defaultCommands
        }
    }

    /// 同步主题到终端缓冲区（主题切换即时生效）
    func applyTheme(_ theme: TerminalTheme) {
        buffer.applyTheme(theme)
    }

    /// 同步字体到缓冲区，使字号/字体族真正作用到每一行的内嵌属性
    func applyFont(name: String, size: Double) {
        buffer.applyFont(name: name, size: size)
    }

    func historyUp() {
        guard !commandHistory.isEmpty, commandHistoryIndex < commandHistory.count - 1 else { return }
        commandHistoryIndex += 1
        currentInput = commandHistory[commandHistory.count - 1 - commandHistoryIndex]
    }

    func historyDown() {
        guard commandHistoryIndex > 0 else {
            commandHistoryIndex = -1
            currentInput = ""
            return
        }
        commandHistoryIndex -= 1
        currentInput = commandHistory[commandHistory.count - 1 - commandHistoryIndex]
    }

}
