import Foundation
import SwiftData

/// 隧道方向：本地转发（`ssh -L`）与远程转发（`ssh -R`）。
enum PortForwardDirection: String, Codable, CaseIterable, Sendable {
    case local
    case remote

    var displayName: String {
        switch self {
        case .local:
            return String(localized: "Local (-L)", comment: "Port forward direction")
        case .remote:
            return String(localized: "Remote (-R)", comment: "Port forward direction")
        }
    }

    var summaryPrefix: String {
        switch self {
        case .local: return "-L"
        case .remote: return "-R"
        }
    }
}

/// 一条端口转发规则。仅保存描述信息，凭据始终留在 Keychain。
@Model
final class PortForwardRule: Identifiable {
    var id: UUID
    /// 关联服务器（`Server.id`）
    var serverId: UUID
    var name: String
    var direction: PortForwardDirection
    /// 监听地址：本地转发固定 127.0.0.1；远程转发为服务器侧监听地址。
    var bindHost: String
    var bindPort: Int
    /// 目标地址：本地转发为服务器可达的远端服务；远程转发为本机服务。
    var targetHost: String
    var targetPort: Int
    var autoStart: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        serverId: UUID,
        name: String = "",
        direction: PortForwardDirection = .local,
        bindHost: String = "127.0.0.1",
        bindPort: Int = 8080,
        targetHost: String = "127.0.0.1",
        targetPort: Int = 80,
        autoStart: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.serverId = serverId
        self.name = name
        self.direction = direction
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.autoStart = autoStart
        self.createdAt = createdAt
    }
}

extension PortForwardRule {
    struct Snapshot: Sendable, Identifiable, Equatable {
        let id: UUID
        let serverId: UUID
        let name: String
        let direction: PortForwardDirection
        let bindHost: String
        let bindPort: Int
        let targetHost: String
        let targetPort: Int
    }

    var snapshot: Snapshot {
        Snapshot(
            id: id,
            serverId: serverId,
            name: name,
            direction: direction,
            bindHost: bindHost,
            bindPort: bindPort,
            targetHost: targetHost,
            targetPort: targetPort
        )
    }

    /// 规则合法性校验：端口范围与必填地址。
    func validationError() -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Name is required", comment: "Port forward validation")
        }
        if !(1...65535).contains(bindPort) {
            return String(localized: "Listen port must be between 1 and 65535", comment: "Port forward validation")
        }
        if !(1...65535).contains(targetPort) {
            return String(localized: "Target port must be between 1 and 65535", comment: "Port forward validation")
        }
        if direction == .remote, bindHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Listen address is required", comment: "Port forward validation")
        }
        if targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Target host is required", comment: "Port forward validation")
        }
        return nil
    }

    /// 供 UI 展示的命令行等价形式，便于用户对照 `ssh -L/-R`。
    var commandPreview: String {
        switch direction {
        case .local:
            return "ssh -L \(bindPort):\(targetHost):\(targetPort) user@host"
        case .remote:
            return "ssh -R \(bindHost):\(bindPort):\(targetHost):\(targetPort) user@host"
        }
    }
}

/// 隧道运行状态。
enum PortForwardStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(connections: Int)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .starting, .running: return true
        case .stopped, .failed: return false
        }
    }

    var displayText: String {
        switch self {
        case .stopped:
            return String(localized: "Stopped", comment: "Port forward status")
        case .starting:
            return String(localized: "Starting...", comment: "Port forward status")
        case .running(let connections):
            return String(localized: "Running · \(connections) connection(s)", comment: "Port forward status")
        case .failed(let message):
            return message
        }
    }
}
