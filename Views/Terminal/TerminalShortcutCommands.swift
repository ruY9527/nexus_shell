import SwiftUI

/// 终端工作区的硬件键盘快捷键注册。
///
/// 实现说明：SwiftUI 的 `.keyboardShortcut` 必須挂在可交互控件上，这里用一层
/// 1×1、不可命中、对辅助功能隐藏的按钮层来承载，既不影响布局，也不会被误触。
/// 路由目标由调用方决定，统一指向「当前焦点窗格」。
@MainActor
struct TerminalShortcutCommands: View {
    let onCreateSession: () -> Void
    let onCloseSession: () -> Void
    let onSelectIndex: (Int) -> Void
    let onToggleSearch: () -> Void
    let onClearScreen: () -> Void
    let onAdjustFont: (TerminalFontSwitcher.Direction) -> Void
    let onLock: () -> Void
    /// 未开启生物识别锁时 Cmd+L 无效（避免给用户假的安全感）。
    let canLock: Bool
    /// 分屏焦点切换（Cmd+\），未分屏时无副作用。
    let onToggleFocus: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            shortcut("New Session", key: "t", modifiers: .command, action: onCreateSession)
            shortcut("Close Session", key: "w", modifiers: .command, action: onCloseSession)

            ForEach(1...9, id: \.self) { index in
                shortcut(
                    "Switch to session \(index)",
                    key: KeyEquivalent(Character("\(index)")),
                    modifiers: .command
                ) {
                    onSelectIndex(index)
                }
            }

            shortcut("Search Output", key: "f", modifiers: .command, action: onToggleSearch)
            shortcut("Clear Screen", key: "k", modifiers: .command, action: onClearScreen)

            // Cmd+= 与 Cmd++ 都映射放大（部分键盘布局需要 shift）
            shortcut("Increase Font", key: "=", modifiers: .command) { onAdjustFont(.increase) }
            shortcut("Increase Font", key: "+", modifiers: [.command, .shift]) { onAdjustFont(.increase) }
            shortcut("Decrease Font", key: "-", modifiers: .command) { onAdjustFont(.decrease) }
            shortcut("Reset Font", key: "0", modifiers: .command) { onAdjustFont(.reset) }

            shortcut("Lock App", key: "l", modifiers: .command, action: onLock)
                .disabled(!canLock)

            shortcut("Toggle Pane Focus", key: "\\", modifiers: .command, action: onToggleFocus)
        }
        .frame(width: 1, height: 1)
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func shortcut(
        _ title: LocalizedStringKey,
        key: KeyEquivalent,
        modifiers: EventModifiers,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
        }
        .keyboardShortcut(key, modifiers: modifiers)
    }
}
