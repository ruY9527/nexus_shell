import Foundation

/// 会话内搜索索引与纯文本日志导出。
extension TerminalBuffer {
    func searchMatches(for query: String, caseSensitive: Bool = false) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return lines.enumerated().compactMap { index, line in
            let matched = caseSensitive
                ? line.rawText.contains(needle)
                : line.rawText.localizedCaseInsensitiveContains(needle)
            return matched ? index : nil
        }
    }

    func exportedText(includeEmptyLines: Bool) -> String {
        let selected = lines.map(\.rawText).filter { includeEmptyLines || !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return selected.joined(separator: "\n")
    }
}
