import Foundation

/// 将历史命令、Quick Commands 和内置常用命令合成为稳定、去重的前缀建议。
/// 本服务不访问 SwiftData，也不发送命令；UI 只负责把选中文本回填到输入框。
struct CommandCompletionService {
    static let commonCommands = [
        "ls", "ls -la", "pwd", "cd", "clear", "top", "htop", "df -h", "free -h",
        "uname -a", "ip a", "whoami", "date", "uptime", "ps aux", "grep", "tail -f",
        "cat", "mkdir", "rm", "cp", "mv", "chmod", "chown", "sudo", "systemctl status",
        "journalctl -f", "docker ps", "docker logs"
    ]

    func suggestions(
        for input: String,
        history: [String],
        quickCommands: [QuickCommand],
        limit: Int = 6
    ) -> [String] {
        let prefix = input.trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, limit > 0 else { return [] }

        let matchingQuickCommands = quickCommands
            .filter { matches($0.command, prefix: prefix) || matches($0.name, prefix: prefix) }
            .map(\.command)
        let candidates = history.filter { matches($0, prefix: prefix) }
            + matchingQuickCommands
            + Self.commonCommands.filter { matches($0, prefix: prefix) }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(limit, candidates.count))

        for command in candidates {
            let key = command.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(command)
            if result.count == limit { break }
        }
        return result
    }

    private func matches(_ candidate: String, prefix: String) -> Bool {
        candidate.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil
    }
}
