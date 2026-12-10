import Foundation

enum WidgetSharedStoreError: Error {
    /// App Group entitlement 未配置（非 Xcode 构建 / 模拟器常见），此时静默降级即可
    case appGroupUnavailable
}

/// App → Widget 的单向共享通道。只写一份只读 JSON 摘要，Widget 侧只读不回写。
/// 真正的 App Group entitlement 与 Widget Extension Target 需在 Xcode 中补齐。
enum WidgetSharedStore {
    static let appGroupIdentifier = "group.com.nexusshell.app"
    static let filename = "widget-summary.json"

    // MARK: - 纯编解码（可单测，不依赖 App Group）

    static func encode(_ summary: WidgetSummary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(summary)
    }

    static func decode(_ data: Data) -> WidgetSummary? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSummary.self, from: data)
    }

    // MARK: - App Group 文件 IO

    static func containerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    static func fileURL(fileManager: FileManager = .default) -> URL? {
        containerURL(fileManager: fileManager)?.appendingPathComponent(filename)
    }

    /// 使用 `Data.write(to:options:)` 的 `.atomic`，避免 Widget 读到半截 JSON。
    static func publish(_ summary: WidgetSummary, fileManager: FileManager = .default) throws {
        guard let url = fileURL(fileManager: fileManager) else {
            throw WidgetSharedStoreError.appGroupUnavailable
        }
        try encode(summary).write(to: url, options: .atomic)
    }

    static func read(fileManager: FileManager = .default) -> WidgetSummary? {
        guard let url = fileURL(fileManager: fileManager),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    @discardableResult
    static func remove(fileManager: FileManager = .default) -> Bool {
        guard let url = fileURL(fileManager: fileManager) else { return false }
        do {
            try fileManager.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }
}
