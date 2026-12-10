import SwiftUI

/// iPad 分屏右窗格的两种形态。
enum TerminalSplitMode: String, CaseIterable, Identifiable, Sendable {
    /// 模式 A：双终端并排
    case terminals
    /// 模式 B：左终端 + 右 SFTP（同一台服务器）
    case files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terminals: return String(localized: "Two Terminals", comment: "Split pane mode")
        case .files: return String(localized: "Terminal + Files", comment: "Split pane mode")
        }
    }

    var systemImage: String {
        switch self {
        case .terminals: return "rectangle.split.2x1"
        case .files: return "folder.badge.gearshape"
        }
    }
}

/// 单个终端窗格：独立的导航栈 + 焦点高亮边框。
///
/// 每个窗格各自拥有 NavigationStack，避免两个 TerminalView 的 toolbar 在同一个
/// 导航栈里互相覆盖（Safari 分屏即为此模式）。
@MainActor
struct TerminalPane: View {
    let viewModel: TerminalViewModel
    let isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            TerminalView(server: viewModel.server, viewModel: viewModel)
                // 每个会话独立视图身份，连接与 ViewModel 由管理器保留
                .id(viewModel.sessionID)
        }
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(isFocused ? palette.brandAccent : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(Text(verbatim: viewModel.server.name))
        .accessibilityValue(isFocused ? Text("Focused pane") : Text("Unfocused pane"))
    }
}

/// 分屏容器：左主窗格 + 右副窗格（双终端或文件浏览）。
@MainActor
struct TerminalSplitWorkspace: View {
    let sessionManager: TerminalSessionManager
    let primary: TerminalViewModel
    let secondary: TerminalViewModel
    @Binding var mode: TerminalSplitMode

    var body: some View {
        HStack(spacing: 1) {
            TerminalPane(
                viewModel: primary,
                isFocused: sessionManager.focusedPane == .primary
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            switch mode {
            case .terminals:
                TerminalPane(
                    viewModel: secondary,
                    isFocused: sessionManager.focusedPane == .secondary
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .files:
                // 同一台服务器的文件浏览：随主窗格服务器切换而重建
                NavigationStack {
                    FileBrowserView(server: primary.server)
                }
                .id(primary.server.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
