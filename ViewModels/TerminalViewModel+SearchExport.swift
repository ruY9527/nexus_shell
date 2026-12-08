import Foundation

/// 会话内搜索命中管理与纯文本日志导出。
@MainActor
extension TerminalViewModel {
    var searchStatus: String {
        guard !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Enter a keyword")
        }
        guard !searchMatches.isEmpty else { return String(localized: "No matches") }
        return String(localized: "\(currentMatchIndex + 1) of \(searchMatches.count)")
    }

    func updateSearch(_ query: String) {
        searchQuery = query
        currentMatchIndex = 0
        refreshSearch()
    }

    func refreshSearch() {
        let matches = buffer.searchMatches(for: searchQuery)
        searchMatches = matches
        let ids = matches.compactMap { index -> UUID? in
            guard buffer.lines.indices.contains(index) else { return nil }
            return buffer.lines[index].id
        }
        matchedLineIDs = Set(ids)
        if matches.isEmpty {
            currentMatchIndex = 0
            currentMatchLineID = nil
        } else {
            currentMatchIndex = min(currentMatchIndex, matches.count - 1)
            currentMatchLineID = ids.indices.contains(currentMatchIndex) ? ids[currentMatchIndex] : nil
        }
    }

    func moveSearch(forward: Bool) {
        guard !searchMatches.isEmpty else { return }
        let count = searchMatches.count
        let delta = forward ? 1 : -1
        currentMatchIndex = (currentMatchIndex + delta + count) % count
        let index = searchMatches[currentMatchIndex]
        currentMatchLineID = buffer.lines.indices.contains(index) ? buffer.lines[index].id : nil
    }

    func closeSearch() {
        showSearchBar = false
        searchQuery = ""
        searchMatches = []
        matchedLineIDs = []
        currentMatchLineID = nil
        currentMatchIndex = 0
    }

    func isMatched(_ line: TerminalLine) -> Bool { matchedLineIDs.contains(line.id) }

    func isCurrentMatch(_ line: TerminalLine) -> Bool {
        guard let currentMatchLineID else { return false }
        return line.id == currentMatchLineID
    }

    func exportLog(includeEmptyLines: Bool, useTextExtension: Bool) {
        let text = buffer.exportedText(includeEmptyLines: includeEmptyLines)
        exportData = Data(text.utf8)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        exportFilename = "terminal-\(formatter.string(from: Date())).\(useTextExtension ? "txt" : "log")"
    }
}
