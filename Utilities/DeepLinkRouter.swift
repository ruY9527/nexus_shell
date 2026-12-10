import Foundation

/// App 侧 Deep Link 路由解析（Widget / URL Scheme 共用）。
///
/// 支持：
/// - `nexusshell://connect/<server-uuid>`
/// - `nexusshell:///connect/<server-uuid>`（无 host 兼容形式）
///
/// 本类型只负责解析，不做任何会话创建；跳转必须经 `ContentView` 的锁屏门禁。
enum DeepLinkRoute: Equatable, Sendable {
    case connect(UUID)

    static let scheme = "nexusshell"

    static func parse(_ url: URL) -> DeepLinkRoute? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.lowercased() ?? ""
        let parts = url.pathComponents.filter { $0 != "/" }

        if host == "connect" {
            guard parts.count == 1, let identifier = UUID(uuidString: parts[0]) else { return nil }
            return .connect(identifier)
        }

        // Widget 在某些系统版本上会生成 nexusshell:///connect/<uuid>
        if host.isEmpty, parts.count == 2, parts[0].lowercased() == "connect",
           let identifier = UUID(uuidString: parts[1]) {
            return .connect(identifier)
        }
        return nil
    }
}
