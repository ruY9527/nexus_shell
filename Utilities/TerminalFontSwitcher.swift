import Foundation

/// 终端字号统一调整器（Cmd + / - / 0）。
///
/// 字号持久化在 `AppDefaults.Keys.terminalFontSize`，修改后广播通知让所有终端视图
/// 立刻应用——避免每个 TerminalView 各自读一份 @State 导致快捷键只影响当前窗格。
enum TerminalFontSwitcher {
    static let minimum: Double = 10
    static let maximum: Double = 24
    static let defaultSize: Double = 14

    enum Direction: String, Sendable {
        case increase
        case decrease
        case reset
    }

    /// 调整字号并返回新值（已 clamp 到 10...24）。
    @discardableResult
    static func adjust(_ direction: Direction, defaults: UserDefaults = .standard) -> Double {
        let current = clamped(defaults.double(forKey: AppDefaults.Keys.terminalFontSize))
        let next: Double
        switch direction {
        case .increase: next = min(maximum, current + 1)
        case .decrease: next = max(minimum, current - 1)
        case .reset: next = defaultSize
        }
        defaults.set(next, forKey: AppDefaults.Keys.terminalFontSize)
        NotificationCenter.default.post(name: .nexusShellTerminalFontDidChange, object: next)
        return next
    }

    static func currentSize(defaults: UserDefaults = .standard) -> Double {
        clamped(defaults.double(forKey: AppDefaults.Keys.terminalFontSize))
    }

    /// 0 或未设置时回退默认字号（`UserDefaults.double` 对缺失键返回 0）。
    private static func clamped(_ value: Double) -> Double {
        guard value > 0 else { return defaultSize }
        return min(maximum, max(minimum, value))
    }
}
