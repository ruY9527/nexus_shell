import SwiftUI

/// 机械键帽风辅助工具栏：CTRL 锁定态 + 方向键 + 常用控制键 + 符号 + 命令输入行。
@MainActor
struct TerminalToolbar: View {
    @Bindable var viewModel: TerminalViewModel
    var isInputFocused: FocusState<Bool>.Binding
    @Environment(\.colorScheme) private var colorScheme
    /// CTRL 锁定：开启后点击普通键发送对应的控制字符（如 C → \u{03}）
    @State private var ctrlLocked: Bool = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            Divider().background(palette.borderSubtle)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    // 搜索与日志导出快捷入口
                    KeycapButton(label: nil, symbol: "magnifyingglass", isActive: viewModel.showSearchBar, palette: palette) {
                        viewModel.showSearchBar.toggle()
                        if !viewModel.showSearchBar { viewModel.closeSearch() }
                    }
                    .accessibilityLabel("Search Output")

                    KeycapButton(label: nil, symbol: "square.and.arrow.up", isActive: false, palette: palette) {
                        viewModel.exportLog(includeEmptyLines: true, useTextExtension: false)
                    }
                    .accessibilityLabel("Export Log")

                    Divider().frame(height: 20)

                    // CTRL 锁定态键帽
                    KeycapButton(label: "CTRL", symbol: nil, isActive: ctrlLocked, palette: palette) {
                        HapticManager.impact(.light)
                        ctrlLocked.toggle()
                    }

                    KeycapButton(label: "ESC", symbol: nil, isActive: false, palette: palette) {
                        viewModel.sendSpecialKey(.escape)
                    }
                    KeycapButton(label: "TAB", symbol: nil, isActive: false, palette: palette) {
                        viewModel.sendSpecialKey(.tab)
                    }
                    controlKey("C", byte: "\u{03}")
                    controlKey("D", byte: "\u{04}")
                    controlKey("Z", byte: "\u{1A}")
                    controlKey("L", byte: "\u{0C}")
                    controlKey("A", byte: "\u{01}")
                    controlKey("E", byte: "\u{05}")

                    Divider().frame(height: 20)

                    KeycapButton(label: nil, symbol: "arrow.up", isActive: false, palette: palette) { viewModel.sendSpecialKey(.arrowUp) }
                    KeycapButton(label: nil, symbol: "arrow.down", isActive: false, palette: palette) { viewModel.sendSpecialKey(.arrowDown) }
                    KeycapButton(label: nil, symbol: "arrow.left", isActive: false, palette: palette) { viewModel.sendSpecialKey(.arrowLeft) }
                    KeycapButton(label: nil, symbol: "arrow.right", isActive: false, palette: palette) { viewModel.sendSpecialKey(.arrowRight) }

                    Divider().frame(height: 20)

                    // 常用符号
                    ForEach(["/", "-", "|", ">", "~", "*"], id: \.self) { symbol in
                        KeycapButton(label: symbol, symbol: nil, isActive: false, palette: palette) {
                            viewModel.sendRaw(symbol)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
            }
            .background(palette.elevated)

            if !viewModel.commandSuggestions.isEmpty {
                commandSuggestionsRow
            }

            // 命令输入行：$ 前缀 + 输入框 + 键盘显隐键 + 独立发送按钮（支持空回车）
            HStack(spacing: 8) {
                Text("$")
                    .font(NexusTheme.mono(16, weight: .bold))
                    .foregroundStyle(palette.connected)

                TextField("Enter command...", text: $viewModel.currentInput)
                    .textFieldStyle(.plain)
                    .font(NexusTheme.mono(15))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.send)
                    .focused(isInputFocused)
                    .onChange(of: viewModel.currentInput) { oldValue, newValue in
                        handleCtrlInput(oldValue: oldValue, newValue: newValue)
                    }
                    .onSubmit {
                        submitCommandKeepingKeyboard()
                    }

                Button {
                    HapticManager.impact(.light)
                    isInputFocused.wrappedValue.toggle()
                } label: {
                    Image(systemName: isInputFocused.wrappedValue ? "keyboard.chevron.compact.down" : "keyboard")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isInputFocused.wrappedValue ? "Hide Keyboard" : "Show Keyboard")

                Button {
                    HapticManager.impact(.medium)
                    submitCommandKeepingKeyboard()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.brandAccent)
                }
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.card)
            .contentShape(Rectangle())
            .onTapGesture {
                isInputFocused.wrappedValue = true
            }
        }
    }

    /// 发送命令后保持键盘展开，避免连续输入指令时每次回车都要重新点输入框。
    private func submitCommandKeepingKeyboard() {
        viewModel.sendCommand(viewModel.currentInput)
        Task { @MainActor in
            isInputFocused.wrappedValue = true
        }
    }

    /// 点击建议只回填输入框，不调用 sendCommand。
    private var commandSuggestionsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.commandSuggestions, id: \.self) { command in
                    Button {
                        viewModel.currentInput = command
                        HapticManager.selection()
                    } label: {
                        Text(command)
                            .font(NexusTheme.mono(12))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(palette.elevated)
                            .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.keycap))
                            .overlay {
                                RoundedRectangle(cornerRadius: NexusTheme.Radius.keycap)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(command)
                    .accessibilityHint("Fill command without sending")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(palette.card)
        .accessibilityLabel("Command suggestions")
    }

    /// 固定控制键始终直接发送控制字符，与 CTRL 锁定状态无关。
    private func controlKey(_ letter: String, byte: String) -> some View {
        KeycapButton(label: "^" + letter, symbol: nil, isActive: false, palette: palette) {
            viewModel.sendRaw(byte)
        }
    }

    /// CTRL 锁定后，下一次追加输入的 ASCII 字母会转换为控制字符并直接发送。
    private func handleCtrlInput(oldValue: String, newValue: String) {
        guard ctrlLocked,
              newValue.count == oldValue.count + 1,
              newValue.hasPrefix(oldValue),
              let scalar = newValue.unicodeScalars.last,
              (65...90).contains(scalar.value) || (97...122).contains(scalar.value) else { return }

        ctrlLocked = false
        viewModel.currentInput = oldValue
        let uppercase = scalar.value & 0xDF
        guard let control = UnicodeScalar(uppercase - 64) else { return }
        viewModel.sendRaw(String(control))
        HapticManager.impact(.light)
    }
}

/// 单个机械键帽
private struct KeycapButton: View {
    let label: String?
    let symbol: String?
    let isActive: Bool
    let palette: NexusTheme.Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                } else if let label {
                    Text(label).font(NexusTheme.mono(13, weight: .semibold))
                }
            }
            .foregroundStyle(isActive ? .white : palette.primaryText)
            .frame(minWidth: 34, minHeight: 30)
            .padding(.horizontal, 6)
            .background(isActive ? AnyShapeStyle(palette.auroraGradient) : AnyShapeStyle(palette.card))
            .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.keycap))
            .overlay {
                RoundedRectangle(cornerRadius: NexusTheme.Radius.keycap)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
        }
        .buttonStyle(.plain)
    }
}

private struct TerminalToolbarPreviewWrapper: View {
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack {
            Spacer()
            TerminalToolbar(viewModel: TerminalViewModel(server: .preview), isInputFocused: $isFocused)
        }
    }
}

#Preview {
    TerminalToolbarPreviewWrapper()
}
