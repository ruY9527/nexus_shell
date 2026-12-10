import Foundation

/// 批量命令预设：一键填入常用运维命令。
///
/// `title` 同时是本地化 key（UI 通过 `Text(LocalizedStringKey(title))` 展示），
/// 因此新增预设必须同步 `Resources/Localizable.xcstrings`。
struct BatchCommandPreset: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// 含 `{{param}}` 的预设会先弹参数面板，渲染后再执行。
    let command: String
    let systemImage: String
    /// 破坏性操作（重启服务等）执行前必须二次确认。
    let isDestructive: Bool

    var takesParameters: Bool { SnippetTemplateParser.isTemplate(command) }
    var needsConfirmation: Bool { isDestructive }

    /// 本地化标题。逐条 `String(localized:)` 便于静态扫描与翻译维护；
    /// `title` 仅作为兜底与测试断言的英文原文。
    var localizedTitle: String {
        switch id {
        case "uptime": return String(localized: "Uptime", comment: "Batch preset title")
        case "disk": return String(localized: "Disk Usage", comment: "Batch preset title")
        case "memory": return String(localized: "Memory", comment: "Batch preset title")
        case "load": return String(localized: "Load Average", comment: "Batch preset title")
        case "syslog": return String(localized: "Tail Syslog", comment: "Batch preset title")
        case "service": return String(localized: "Restart Service", comment: "Batch preset title")
        default: return title
        }
    }

    static let all: [BatchCommandPreset] = [
        BatchCommandPreset(
            id: "uptime",
            title: "Uptime",
            command: "uptime",
            systemImage: "clock.arrow.circlepath",
            isDestructive: false
        ),
        BatchCommandPreset(
            id: "disk",
            title: "Disk Usage",
            command: "df -h /",
            systemImage: "internaldrive",
            isDestructive: false
        ),
        BatchCommandPreset(
            id: "memory",
            title: "Memory",
            command: "free -h",
            systemImage: "memorychip",
            isDestructive: false
        ),
        BatchCommandPreset(
            id: "load",
            title: "Load Average",
            command: "cat /proc/loadavg",
            systemImage: "chart.line.uptrend.xyaxis",
            isDestructive: false
        ),
        BatchCommandPreset(
            id: "syslog",
            title: "Tail Syslog",
            command: "tail -n 50 {{path:/var/log/syslog}}",
            systemImage: "doc.text.magnifyingglass",
            isDestructive: false
        ),
        BatchCommandPreset(
            id: "service",
            title: "Restart Service",
            command: "sudo systemctl restart {{service:nginx}}",
            systemImage: "arrow.clockwise",
            isDestructive: true
        )
    ]

    static func preset(id: String) -> BatchCommandPreset? {
        all.first { $0.id == id }
    }
}

/// 结果筛选：全部 / 成功 / 失败。
enum BatchResultFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case succeeded
    case failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All", comment: "Batch result filter")
        case .succeeded: return String(localized: "Succeeded", comment: "Batch result filter")
        case .failed: return String(localized: "Failed", comment: "Batch result filter")
        }
    }

    func matches(_ result: BatchCommandResult) -> Bool {
        switch self {
        case .all: return true
        case .succeeded: return result.succeeded
        case .failed: return !result.succeeded
        }
    }
}
