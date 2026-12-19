import Foundation

/// 独立日志尾随查看器的日志来源。
enum LogTailSource: Equatable, Sendable {
    case file(path: String)
    case journald(unit: String)

    var displayLabel: String {
        switch self {
        case .file(let path): return path
        case .journald(let unit): return unit
        }
    }
}

enum LogTailMode: String, CaseIterable, Identifiable, Sendable {
    case file
    case journald

    var id: String { rawValue }
}

enum LogTailError: LocalizedError, Equatable {
    case invalidPath(String)
    case invalidUnit(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return String(localized: "Invalid absolute log path: \(path)", comment: "Log tailer invalid path")
        case .invalidUnit(let unit):
            return String(localized: "Refused unsafe identifier: \(unit)", comment: "Service control safety guard")
        }
    }
}

/// 日志尾随命令构造、安全转义与行过滤纯函数（100% 可单测）。
enum LogTailerParser {
    static let minLines = 20
    static let maxLines = 500
    static let defaultLines = 150

    static let commonFilePresets: [String] = [
        "/var/log/syslog",
        "/var/log/messages",
        "/var/log/auth.log",
        "/var/log/nginx/error.log",
        "/var/log/nginx/access.log"
    ]

    /// 绝对路径校验：必须以 `/` 开头、非空、≤ 512 字符、不含换行或空字符。
    static func isValidLogPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512, trimmed.hasPrefix("/") else { return false }
        return !trimmed.unicodeScalars.contains { scalar in
            scalar.value == 0 || scalar.value == 10 || scalar.value == 13
        }
    }

    /// POSIX 单引号安全转义：包进 `'...'`，内部 `'` 替换为 `'\''`。
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 构造受控只读日志读取命令。
    static func command(for source: LogTailSource, lines: Int = defaultLines) throws -> String {
        let clamped = min(max(lines, minLines), maxLines)
        switch source {
        case .file(let rawPath):
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidLogPath(path) else { throw LogTailError.invalidPath(rawPath) }
            return "tail -n \(clamped) -- \(shellQuote(path)) 2>&1"
        case .journald(let rawUnit):
            let unit = rawUnit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ServiceControlParser.isValidSystemdUnit(unit) else { throw LogTailError.invalidUnit(rawUnit) }
            return "journalctl -u \(unit) -n \(clamped) --no-pager 2>&1"
        }
    }

    /// 拆分输出为行数组并限制最大行数，避免内存无界增长。
    static func splitLines(_ output: String, maxLines: Int = maxLines) -> [String] {
        var lines = output.components(separatedBy: .newlines)
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        if lines.count > maxLines {
            return Array(lines.suffix(maxLines))
        }
        return lines
    }

    static func filterLines(_ lines: [String], query: String) -> [String] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return lines }
        return lines.filter { $0.lowercased().contains(needle) }
    }
}
