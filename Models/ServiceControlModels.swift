import Foundation

// MARK: - Docker / systemd 轻量运维领域模型（纯值类型，Sendable）

enum ServiceControlTab: String, CaseIterable, Identifiable, Sendable {
    case docker
    case systemd

    var id: String { rawValue }
}

/// 受控的启停操作枚举。rawValue 直接作为 docker / systemctl 子命令，禁止自由文本拼接。
enum ServiceControlAction: String, CaseIterable, Identifiable, Sendable {
    case start
    case stop
    case restart

    var id: String { rawValue }
    var isDestructive: Bool { self == .stop }
}

struct DockerContainerItem: Sendable, Identifiable, Equatable {
    /// 容器短 ID（已通过严格字符集校验）
    let id: String
    let name: String
    let image: String
    let state: String
    let status: String
    let ports: String

    var isRunning: Bool { state.lowercased() == "running" }
}

struct SystemdUnitItem: Sendable, Identifiable, Equatable {
    /// Unit 名称（例如 nginx.service）
    var id: String { name }
    let name: String
    let loadState: String
    let activeState: String
    let subState: String
    let description: String

    var isActive: Bool { activeState.lowercased() == "active" }
    var isFailed: Bool { activeState.lowercased() == "failed" }
}

struct ServiceControlSnapshot: Sendable, Equatable {
    let capturedAt: Date
    let dockerAvailable: Bool
    let systemdAvailable: Bool
    let containers: [DockerContainerItem]
    let units: [SystemdUnitItem]
}

enum ServiceControlError: LocalizedError, Equatable {
    case invalidTargetIdentifier(String)
    case commandFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidTargetIdentifier(let value):
            return String(localized: "Refused unsafe identifier: \(value)", comment: "Service control safety guard")
        case .commandFailure(let detail):
            let reason = detail.isEmpty ? String(localized: "Unknown error", comment: "Signal failure detail fallback") : detail
            return String(localized: "Service command failed: \(reason)", comment: "Service control command failure")
        }
    }
}
