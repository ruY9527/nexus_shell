import SwiftUI

/// 全局设计系统：统一色彩、圆角、描边与等宽排版规范。
/// 深色为「深邃石墨黑」，浅色为「清爽浅色」，均带 1px 微光描边的卡片表面。
enum NexusTheme {
    /// 一套完整的界面调色板
    struct Palette {
        let surfaceCanvas: Color
        let card: Color
        let elevated: Color
        let borderSubtle: Color
        let primaryText: Color
        let secondaryText: Color
        let brand: Color
        let brandAccent: Color
        let connected: Color
        let connecting: Color
        let error: Color
        let muted: Color

        /// 极光蓝渐变（品牌强调）
        var auroraGradient: LinearGradient {
            LinearGradient(
                colors: [Color(hex: "#38BDF8"), Color(hex: "#6366F1")],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }

        /// 在线状态胶囊背景（语义色 15% 透明）
        var connectedTint: Color { connected.opacity(0.15) }
        var connectingTint: Color { connecting.opacity(0.15) }
        var errorTint: Color { error.opacity(0.15) }
    }

    static let dark = Palette(
        surfaceCanvas: Color(hex: "#0A0E17"),
        card: Color(hex: "#131A27"),
        elevated: Color(hex: "#1C2536"),
        borderSubtle: Color.white.opacity(0.08),
        primaryText: Color(hex: "#E6EDF7"),
        secondaryText: Color(hex: "#93A1B5"),
        brand: Color(hex: "#3B82F6"),
        brandAccent: Color(hex: "#60A5FA"),
        connected: Color(hex: "#22C55E"),
        connecting: Color(hex: "#F59E0B"),
        error: Color(hex: "#EF4444"),
        muted: Color(hex: "#64748B")
    )

    static let light = Palette(
        surfaceCanvas: Color(hex: "#F4F6FA"),
        card: Color(hex: "#FFFFFF"),
        elevated: Color(hex: "#EEF2F7"),
        borderSubtle: Color.black.opacity(0.06),
        primaryText: Color(hex: "#0F172A"),
        secondaryText: Color(hex: "#475569"),
        brand: Color(hex: "#2563EB"),
        brandAccent: Color(hex: "#3B82F6"),
        connected: Color(hex: "#16A34A"),
        connecting: Color(hex: "#D97706"),
        error: Color(hex: "#DC2626"),
        muted: Color(hex: "#64748B")
    )

    static func palette(_ scheme: ColorScheme) -> Palette {
        scheme == .dark ? dark : light
    }

    /// 统一圆角规范
    enum Radius {
        static let card: CGFloat = 16
        static let button: CGFloat = 12
        static let keycap: CGFloat = 8
        static let capsule: CGFloat = 999
    }

    /// 等宽技术数据（地址 / 端口 / 指纹 / 计时）统一使用，带等宽数字。
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// 便捷注入当前配色：@Environment(\.nxPalette) 或直接 NexusTheme.palette(colorScheme)
private struct NxPaletteKey: EnvironmentKey {
    static let defaultValue = NexusTheme.palette(.dark)
}

extension EnvironmentValues {
    var nxPalette: NexusTheme.Palette {
        get { self[NxPaletteKey.self] }
        set { self[NxPaletteKey.self] = newValue }
    }
}

/// 为视图树注入随 colorScheme 变化的调色板
struct NxPaletteProvider: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.nxPalette, NexusTheme.palette(scheme))
    }
}

extension View {
    func nxPaletteProvider() -> some View { modifier(NxPaletteProvider()) }
}

// MARK: - 可复用视觉组件

/// 在线/连接中状态点（Connected 带呼吸脉冲）
struct NXStatusDot: View {
    let status: NXConnectionStatus
    @Environment(\.nxPalette) private var palette
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                if status == .connected {
                    Circle().stroke(color.opacity(0.6), lineWidth: 1)
                        .scaleEffect(pulsing ? 1.9 : 1)
                        .opacity(pulsing ? 0 : 0.9)
                        .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulsing)
                        .onAppear { pulsing = true }
                }
            }
    }

    private var color: Color {
        switch status {
        case .connected: return palette.connected
        case .connecting: return palette.connecting
        case .disconnected: return palette.muted
        }
    }
}

enum NXConnectionStatus {
    case connected, connecting, disconnected
}

/// 渐变圆角服务器图标（44×44）
struct NXServerAvatar: View {
    let name: String
    let color: Color
    let systemImage: String

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 44, height: 44)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// 标签胶囊
struct NXTagCapsule: View {
    let text: String
    @Environment(\.nxPalette) private var palette
    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.elevated)
            .foregroundStyle(palette.secondaryText)
            .clipShape(Capsule())
            .overlay { Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.5) }
    }
}
