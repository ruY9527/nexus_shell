import Foundation

/// Widget 可见的单台服务器摘要。**只读、非敏感**：只有名称与状态，
/// 不含主机地址、凭据、命令输出或任何 Keychain 引用。
struct WidgetServerSummary: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// `HealthCheckStatus.rawValue`，未知值在 Widget 侧按未检查处理
    var status: String
    var lastConnectedAt: Date?
}

/// App 与 Widget 之间通过 App Group 共享的只读摘要。
/// 整个结构体在编码层就不包含凭据字段，避免后续误把敏感数据写进去。
struct WidgetSummary: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var generatedAt: Date
    /// 按最近连接时间倒序排列的常用服务器（最多 5 台）
    var servers: [WidgetServerSummary]
    var healthyCount: Int
    var warningCount: Int
    var criticalCount: Int
    var unreachableCount: Int
    var lastHealthCheckAt: Date?

    init(schemaVersion: Int = WidgetSummary.currentSchemaVersion,
         generatedAt: Date,
         servers: [WidgetServerSummary],
         healthyCount: Int,
         warningCount: Int,
         criticalCount: Int,
         unreachableCount: Int,
         lastHealthCheckAt: Date? = nil) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.servers = Array(servers.prefix(5))
        self.healthyCount = healthyCount
        self.warningCount = warningCount
        self.criticalCount = criticalCount
        self.unreachableCount = unreachableCount
        self.lastHealthCheckAt = lastHealthCheckAt
    }

    /// 兼容旧版本/手工构造的摘要：缺失数组与计数一律兜底为 0，绝不因为缺字段让 Widget 崩溃。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        generatedAt = try container.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        servers = try container.decodeIfPresent([WidgetServerSummary].self, forKey: .servers) ?? []
        healthyCount = try container.decodeIfPresent(Int.self, forKey: .healthyCount) ?? 0
        warningCount = try container.decodeIfPresent(Int.self, forKey: .warningCount) ?? 0
        criticalCount = try container.decodeIfPresent(Int.self, forKey: .criticalCount) ?? 0
        unreachableCount = try container.decodeIfPresent(Int.self, forKey: .unreachableCount) ?? 0
        lastHealthCheckAt = try container.decodeIfPresent(Date.self, forKey: .lastHealthCheckAt)
    }

    /// 从健康检查完成后的内存数据构建摘要。只读取元数据和状态枚举。
    @MainActor
    static func make(servers: [Server],
                     results: [UUID: HealthCheckResult],
                     now: Date = Date()) -> WidgetSummary {
        let ordered = servers.sorted {
            ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast)
        }
        let entries = ordered.prefix(5).map { server in
            WidgetServerSummary(
                id: server.id,
                name: server.name,
                status: results[server.id]?.status.rawValue ?? HealthCheckStatus.notChecked.rawValue,
                lastConnectedAt: server.lastConnected
            )
        }
        var counts: [HealthCheckStatus: Int] = [:]
        for status in results.values.map(\.status) {
            counts[status, default: 0] += 1
        }
        return WidgetSummary(
            generatedAt: now,
            servers: entries,
            healthyCount: counts[.healthy, default: 0],
            warningCount: counts[.warning, default: 0],
            criticalCount: counts[.critical, default: 0],
            unreachableCount: counts[.unreachable, default: 0] + counts[.notChecked, default: 0],
            lastHealthCheckAt: results.values.map(\.checkedAt).max()
        )
    }
}
