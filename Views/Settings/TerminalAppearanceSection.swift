import SwiftUI

/// 设置页「终端」区块：实时预览 + 主题卡片 + 字号 / 字体 / 触感反馈。
///
/// 从 `SettingsView` 抽出（原文件超 400 行），行为与文案保持不变。
@MainActor
struct TerminalAppearanceSection: View {
    let viewModel: SettingsViewModel
    let themeID: String
    let onSelectTheme: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        Section {
            preview
                .listRowInsets(EdgeInsets())

            // 横向 5 套主题卡片选择器
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(TerminalTheme.all) { theme in
                        themeCard(theme)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets())

            VStack(alignment: .leading) {
                Text(String(localized: "Font Size: \(Int(viewModel.terminalFontSize))", comment: "Settings label"))
                Slider(
                    value: Binding(
                        get: { viewModel.terminalFontSize },
                        set: { viewModel.terminalFontSize = $0; viewModel.saveSettings() }
                    ),
                    in: 10...24,
                    step: 1
                )
            }

            Picker("Font", selection: Binding(
                get: { viewModel.terminalFontName },
                set: { viewModel.terminalFontName = $0; viewModel.saveSettings() }
            )) {
                // 去掉 iOS 不存在的 Monaco，改用系统实际可用的等宽字体
                Text("SF Mono").tag("SF Mono")
                Text("Menlo").tag("Menlo")
                Text("Courier New").tag("Courier New")
                Text("Courier").tag("Courier")
            }

            Toggle(isOn: Binding(
                get: { viewModel.hapticFeedback },
                set: { viewModel.hapticFeedback = $0; viewModel.saveSettings() }
            )) {
                Label("Haptic Feedback", systemImage: "iphone.radiowaves.left.and.right")
            }
        } header: {
            Text("Terminal")
        }
    }

    // MARK: - 预览

    private var preview: some View {
        let theme = TerminalThemeStore.current
        let previewFont = viewModel.terminalFontName == "SF Mono"
            ? Font.system(size: viewModel.terminalFontSize, design: .monospaced)
            : Font.custom(viewModel.terminalFontName, size: viewModel.terminalFontSize)
        return ZStack(alignment: .topLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    Text("$ ").foregroundStyle(theme.palette[4])
                    Text("ssh user@host").foregroundStyle(theme.foreground)
                    Rectangle().fill(theme.cursor).frame(width: 7, height: viewModel.terminalFontSize)
                }

                Text("Welcome to Nexus Shell").foregroundStyle(theme.palette[2])

                // 16 色色板
                HStack(spacing: 3) {
                    ForEach(0..<16, id: \.self) { index in
                        Rectangle()
                            .fill(theme.color(index: index))
                            .frame(maxWidth: .infinity)
                            .frame(height: 10)
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                }
            }
            .font(previewFont)
            .padding(14)
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .padding(.horizontal, 16)
    }

    private func themeCard(_ theme: TerminalTheme) -> some View {
        let selected = theme.id == themeID
        return Button {
            onSelectTheme(theme.id)
            HapticManager.selection()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    theme.background
                    HStack(spacing: 3) {
                        ForEach([1, 2, 4, 5, 6], id: \.self) { index in
                            Circle().fill(theme.color(index: index)).frame(width: 8, height: 8)
                        }
                    }
                    .padding(7)
                }
                .frame(width: 96, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Text(theme.name)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
            }
            .padding(6)
            .background(selected ? palette.brand.opacity(0.18) : palette.elevated)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? palette.brand : palette.borderSubtle, lineWidth: selected ? 2 : 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
    }
}
