import SwiftUI

/// 快捷键速查表：同时用于设置页入口与终端工具栏「键盘」按钮。
///
/// iPad 外接键盘长按 `Cmd` 时，系统只展示菜单项对应的快捷键；
/// 因此这里额外提供一份可读清单，覆盖全部已注册快捷键。
@MainActor
struct ShortcutCheatSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private struct Item: Identifiable {
        let id: String
        let keys: String
        let title: LocalizedStringKey
    }

    private struct Group: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let items: [Item]
    }

    private var groups: [Group] {
        [
            Group(id: "session", title: "Session", items: [
                Item(id: "new", keys: "⌘ T", title: "New session for the current server"),
                Item(id: "close", keys: "⌘ W", title: "Close the focused session"),
                Item(id: "tabs", keys: "⌘ 1 – ⌘ 9", title: "Switch to the 1st…9th session tab")
            ]),
            Group(id: "output", title: "Output", items: [
                Item(id: "search", keys: "⌘ F", title: "Open or focus output search"),
                Item(id: "clear", keys: "⌘ K", title: "Clear the screen")
            ]),
            Group(id: "display", title: "Display", items: [
                Item(id: "zoomIn", keys: "⌘ +", title: "Increase terminal font size"),
                Item(id: "zoomOut", keys: "⌘ −", title: "Decrease terminal font size"),
                Item(id: "zoomReset", keys: "⌘ 0", title: "Reset terminal font size")
            ]),
            Group(id: "security", title: "Security", items: [
                Item(id: "lock", keys: "⌘ L", title: "Lock the app immediately (requires biometric lock)")
            ]),
            Group(id: "split", title: "Split Pane", items: [
                Item(id: "splitToggle", keys: "⌘ \\", title: "Toggle focus between split panes")
            ])
        ]
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(item.keys)
                                    .font(NexusTheme.mono(13))
                                    .foregroundStyle(palette.brandAccent)
                                    .frame(minWidth: 84, alignment: .leading)
                                Text(item.title)
                                    .font(.callout)
                                    .foregroundStyle(palette.primaryText)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section {
                    Text("Shortcuts work with an external hardware keyboard on iPad and in iPad Simulator.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .navigationTitle("Keyboard Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
