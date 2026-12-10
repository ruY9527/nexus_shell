import SwiftUI
import UIKit

// MARK: - Color Extensions

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }

    var hexString: String {
        let uiColor = UIColor(self)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        // getRed 会把广色域（Display P3）颜色转换到 sRGB 校准空间并返回 0...1，
        // 直接读 cgColor.components 在广色域下会得到 >1 或负数，乘以 255 后越界。
        // 再手动 clamp，避免浮点误差导致 Int 截断成负数或超过 255。
        if uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            let r = Int(max(0, min(1, red)) * 255)
            let g = Int(max(0, min(1, green)) * 255)
            let b = Int(max(0, min(1, blue)) * 255)
            return String(format: "#%02X%02X%02X", r, g, b)
        }

        // 灰度色（systemGray 等）走 getWhite 分支
        var white: CGFloat = 0
        var whiteAlpha: CGFloat = 0
        guard uiColor.getWhite(&white, alpha: &whiteAlpha) else { return "#000000" }
        let gray = Int(max(0, min(1, white)) * 255)
        return String(format: "#%02X%02X%02X", gray, gray, gray)
    }
}

// MARK: - Date Extensions

extension Date {
    var relativeFormatted: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: self, relativeTo: Date())
    }

    var shortFormatted: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: self)
    }
}

// MARK: - View Extensions

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }

    func cardStyle() -> some View {
        self
            .padding()
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }

}

enum HapticManager {
    /// 与 AppDefaults.register() 的 haptic_feedback=true 保持一致。
    /// 用 object(forKey:) 而非 bool(forKey:) 是为了即使 register 尚未执行也能拿到正确默认值。
    private static var isEnabled: Bool {
        guard let value = UserDefaults.standard.object(forKey: AppDefaults.Keys.hapticFeedback) as? Bool else {
            return true
        }
        return value
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    static func selection() {
        guard isEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

// MARK: - String Extensions

extension String {
    var isIPAddress: Bool {
        let parts = self.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { Int($0) != nil && Int($0)! >= 0 && Int($0)! <= 255 }
    }

    var truncated: String {
        if count > 50 {
            return String(prefix(47)) + "..."
        }
        return self
    }
}

// MARK: - Notification Names

extension Notification.Name {
    /// 删除服务器时广播，object 为被删除服务器的 UUID；终端据此断开对应活跃会话。
    static let nexusShellDidDeleteServer = Notification.Name("nexusShellDidDeleteServer")
    /// SwiftData 持久化成功后广播，列表页据此重新拉取以刷新排序与 lastConnected。
    static let nexusShellDataDidSave = Notification.Name("nexusShellDataDidSave")
    /// 一次健康巡检全部结束后广播，用于刷新列表徽标与可选通知。
    static let nexusShellHealthCheckDidFinish = Notification.Name("nexusShellHealthCheckDidFinish")
    /// 终端字号变化（object 为新字号 Double），由 Cmd + / - / 0 触发、所有终端视图同步应用。
    static let nexusShellTerminalFontDidChange = Notification.Name("nexusShellTerminalFontDidChange")
}

// MARK: - Array Extensions

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
