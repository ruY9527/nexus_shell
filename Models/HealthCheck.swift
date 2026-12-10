import Foundation
import SwiftData

/// 自定义健康检查的判定方式。
enum HealthCheckRuleKind: String, Codable, CaseIterable, Sendable {
    /// 退出码等于期望值（默认 0）
    case exitCode
    /// 输出包含指定关键字
    case outputContains
    /// 输出匹配指定正则
    case outputMatchesRegex

    var displayName: String {
        switch self {
        case .exitCode:
            return String(localized: "Exit Code", comment: "Health check rule kind")
        case .outputContains:
            return String(localized: "Output Contains", comment: "Health check rule kind")
        case .outputMatchesRegex:
            return String(localized: "Regex Match", comment: "Health check rule kind")
        }
    }

    var placeholder: String {
        switch self {
        case .exitCode:
            return "0"
        case .outputContains:
            return "active (running)"
        case .outputMatchesRegex:
            return "^active"
        }
    }
}

/// 单条自定义健康检查规则。
/// `serverId == nil` 表示全局预设（可复用给所有服务器）；非 nil 表示仅对该服务器生效。
@Model
final class HealthCheckRule: Identifiable {
    var id: UUID
    var name: String
    var command: String
    var kind: HealthCheckRuleKind
    /// exitCode 判定时为期望退出码字符串；contains 为关键字；regex 为正则表达式。
    var expectedValue: String
    var timeoutSeconds: Double
    var isEnabled: Bool
    var serverId: UUID?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String = "",
        command: String = "",
        kind: HealthCheckRuleKind = .exitCode,
        expectedValue: String = "0",
        timeoutSeconds: Double = 8,
        isEnabled: Bool = true,
        serverId: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.kind = kind
        self.expectedValue = expectedValue
        self.timeoutSeconds = timeoutSeconds
        self.isEnabled = isEnabled
        self.serverId = serverId
        self.createdAt = createdAt
    }
}

extension HealthCheckRule {
    /// 并发任务使用的不可变快照，绝不把 SwiftData `@Model` 传入并发闭包。
    struct Snapshot: Sendable, Identifiable, Equatable {
        let id: UUID
        let name: String
        let command: String
        let kind: HealthCheckRuleKind
        let expectedValue: String
        let timeoutSeconds: Double
    }

    var snapshot: Snapshot {
        Snapshot(
            id: id,
            name: name,
            command: command,
            kind: kind,
            expectedValue: expectedValue,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// 是否为适用于指定服务器的规则：全局规则 + 该服务器的专属规则。
    func applies(to serverID: UUID) -> Bool {
        guard isEnabled else { return false }
        return serverId == nil || serverId == serverID
    }

    static var defaultPresets: [HealthCheckRule] {
        [
            HealthCheckRule(
                name: String(localized: "System Uptime", comment: "Default health check rule name"),
                command: "uptime",
                kind: .exitCode,
                expectedValue: "0",
                timeoutSeconds: 8
            )
        ]
    }
}

// MARK: - 结果值类型

/// 单项指标的严重程度，用于徽标与详情着色。
enum HealthCheckSeverity: String, Sendable, Equatable {
    case ok
    case warning
    case critical
}

/// 一条内置基础指标（延迟 / CPU / 内存 / 磁盘 / Uptime）。
struct HealthCheckMetric: Sendable, Identifiable, Equatable {
    let id: String
    let title: String
    let value: String
    /// 0...1 的使用率，用于绘制进度条；延迟类指标为 nil。
    let ratio: Double?
    let severity: HealthCheckSeverity
}

/// 单条自定义规则的判定结果。
struct HealthCheckRuleOutcome: Sendable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let command: String
    let passed: Bool
    /// 判定说明（例如「退出码 1 ≠ 期望 0」），用于详情抽屉。
    let detail: String
    let duration: TimeInterval
    let output: String
}

/// 一次巡检的整体状态。
enum HealthCheckStatus: String, Sendable, Equatable {
    case notChecked
    case healthy
    case warning
    case critical
    case unreachable

    var displayName: String {
        switch self {
        case .notChecked:
            return String(localized: "Not checked", comment: "Health status")
        case .healthy:
            return String(localized: "Healthy", comment: "Health status")
        case .warning:
            return String(localized: "Warning", comment: "Health status")
        case .critical:
            return String(localized: "Critical", comment: "Health status")
        case .unreachable:
            return String(localized: "Unreachable", comment: "Health status")
        }
    }

    var symbolName: String {
        switch self {
        case .notChecked: return "circle.dashed"
        case .healthy: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        case .unreachable: return "wifi.slash"
        }
    }
}

/// 一台服务器的巡检结果（Sendable 值类型，可跨线程返回）。
struct HealthCheckResult: Sendable, Identifiable, Equatable {
    /// 服务器 UUID
    let id: UUID
    let serverName: String
    let checkedAt: Date
    let latencyMilliseconds: Int?
    let metrics: [HealthCheckMetric]
    let ruleOutcomes: [HealthCheckRuleOutcome]
    let errorMessage: String?
    /// 首次连接或指纹变更时携带，UI 必须先完成 TOFU 确认才能继续。
    let pendingHostKey: HostKeyDecision?

    var status: HealthCheckStatus {
        if pendingHostKey != nil || errorMessage != nil || latencyMilliseconds == nil {
            return .unreachable
        }
        if ruleOutcomes.contains(where: { !$0.passed }) {
            return .critical
        }
        if metrics.contains(where: { $0.severity != .ok }) {
            return .warning
        }
        return .healthy
    }

    var requiresAttention: Bool {
        switch status {
        case .critical, .unreachable: return true
        default: return false
        }
    }

    static func unreachable(id: UUID, serverName: String, message: String, pendingHostKey: HostKeyDecision? = nil) -> HealthCheckResult {
        HealthCheckResult(
            id: id,
            serverName: serverName,
            checkedAt: Date(),
            latencyMilliseconds: nil,
            metrics: [],
            ruleOutcomes: [],
            errorMessage: message,
            pendingHostKey: pendingHostKey
        )
    }
}
