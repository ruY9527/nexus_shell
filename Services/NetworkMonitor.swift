import Foundation
import Network

/// 网络可达性/接口类型监测。
///
/// 用途：SSH 会话在蜂窝与 Wi-Fi 之间切换、或完全断网时，状态栏需要给出清晰提示，
/// 而不是让用户对着「Disconnected」猜原因。本类只做感知，不发起任何网络请求，
/// 也**不触碰 PTY stdin**（保活由 `SSHService.startLivenessProbe()` 的独立 exec 通道负责）。
@MainActor
@Observable
final class NetworkMonitor {

    /// 粗粒度连通性。`unknown` 只在首帧回调前出现。
    enum Connectivity: Equatable {
        case unknown
        case online
        case offline
    }

    /// 当前主用接口类型，用于展示「已切换到蜂窝网络」这类提示。
    enum InterfaceKind: String, Equatable {
        case unknown
        case wifi
        case cellular
        case wired
        case other

        var displayName: String {
            switch self {
            case .unknown: return String(localized: "Unknown network", comment: "Network interface name")
            case .wifi: return String(localized: "Wi-Fi", comment: "Network interface name")
            case .cellular: return String(localized: "Cellular", comment: "Network interface name")
            case .wired: return String(localized: "Wired", comment: "Network interface name")
            case .other: return String(localized: "Other network", comment: "Network interface name")
            }
        }
    }

    /// 全局共享实例：路径监测是系统级资源，没必要每个 ViewModel 各开一份。
    static let shared = NetworkMonitor()

    private(set) var connectivity: Connectivity = .unknown
    private(set) var interfaceKind: InterfaceKind = .unknown
    /// 系统判定为「按流量计费」（蜂窝/热点），UI 可据此提示大文件传输风险。
    private(set) var isExpensive = false
    /// 路径最近一次变化的时间，供 UI 做短暂的「网络已切换」提示。
    private(set) var lastChangeAt: Date?
    /// 每次路径更新自增；View 可据此触发一次性提示（避免重复弹窗）。
    private(set) var changeGeneration = 0

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.nexusshell.network.monitor")
    private var isStarted = false

    private init() {}

    var isOffline: Bool { connectivity == .offline }
    var isOnline: Bool { connectivity == .online }

    /// 幂等启动。重复调用不会重复注册回调。
    func start() {
        guard !isStarted else { return }
        isStarted = true

        monitor.pathUpdateHandler = { [weak self] path in
            let snapshot = PathSnapshot(
                satisfied: path.status == .satisfied,
                expensive: path.isExpensive,
                kind: Self.interfaceKind(for: path)
            )
            Task { @MainActor [weak self] in
                self?.apply(snapshot)
            }
        }
        monitor.start(queue: queue)
    }

    /// 供状态栏在断线时决定文案：离线时优先提示网络问题，而不是笼统的「Disconnected」。
    func offlineHint() -> String {
        String(localized: "Network unavailable — waiting to reconnect", comment: "Network offline hint")
    }

    /// 网络已恢复但会话仍断开时的提示。
    /// 注意：这里刻意不做插值，避免 `String(localized:)` 生成含 %@ 的复数/占位 key。
    func restoredHint() -> String {
        String(localized: "Network restored — tap Reconnect", comment: "Network restored hint")
    }

    // MARK: - 内部

    /// 跨线程传递的路径快照（NWPath 本身不适合跨隔离域持有）。
    private struct PathSnapshot: Sendable {
        let satisfied: Bool
        let expensive: Bool
        let kind: InterfaceKind
    }

    private func apply(_ snapshot: PathSnapshot) {
        let newConnectivity: Connectivity = snapshot.satisfied ? .online : .offline
        let changed = newConnectivity != connectivity || snapshot.kind != interfaceKind
        connectivity = newConnectivity
        interfaceKind = snapshot.kind
        isExpensive = snapshot.expensive
        guard changed else { return }
        lastChangeAt = Date()
        changeGeneration &+= 1
        AppLogger.network.info(
            "Path changed: \(newConnectivity == .online ? "online" : "offline", privacy: .public) via \(snapshot.kind.rawValue, privacy: .public)"
        )
    }

    private nonisolated static func interfaceKind(for path: NWPath) -> InterfaceKind {
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        if path.usesInterfaceType(.wiredEthernet) { return .wired }
        if path.usesInterfaceType(.loopback) { return .other }
        return path.status == .satisfied ? .other : .unknown
    }
}
