import SwiftUI

/// 一套完整的终端配色：背景/前景/光标/选区 + 16 色 ANSI 色板（索引 0-7 普通色，8-15 高亮色）。
struct TerminalTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let background: Color
    let foreground: Color
    let cursor: Color
    let selection: Color
    let isDark: Bool
    let palette: [Color]

    /// 取 ANSI 色板中的颜色；索引越界时回退前景色。
    func color(index: Int) -> Color {
        guard index >= 0, index < palette.count else { return foreground }
        return palette[index]
    }

    // MARK: - 内置主题

    static let tokyoNight = TerminalTheme(
        id: "tokyo-night", name: "Tokyo Night",
        background: Color(hex: "#1A1B26"), foreground: Color(hex: "#A9B1D6"),
        cursor: Color(hex: "#7AA2F7"), selection: Color(hex: "#343A52").opacity(0.75), isDark: true,
        palette: ["#15161E", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#A9B1D6",
                  "#414868", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#C0CAF5"].map { Color(hex: $0) }
    )

    static let dracula = TerminalTheme(
        id: "dracula", name: "Dracula",
        background: Color(hex: "#282A36"), foreground: Color(hex: "#F8F8F2"),
        cursor: Color(hex: "#F8F8F2"), selection: Color(hex: "#44475A").opacity(0.85), isDark: true,
        palette: ["#21222C", "#FF5555", "#50FA7B", "#F1FA8C", "#BD93F9", "#FF79C6", "#8BE9FD", "#F8F8F2",
                  "#6272A4", "#FF6E6E", "#69FF94", "#FFFFA5", "#D6ACFF", "#FF92DF", "#A4FFFF", "#FFFFFF"].map { Color(hex: $0) }
    )

    static let catppuccinMocha = TerminalTheme(
        id: "catppuccin-mocha", name: "Catppuccin Mocha",
        background: Color(hex: "#1E1E2E"), foreground: Color(hex: "#CDD6F4"),
        cursor: Color(hex: "#F5E0DC"), selection: Color(hex: "#585B70").opacity(0.8), isDark: true,
        palette: ["#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#CBA6F7", "#94E2D5", "#BAC2DE",
                  "#585B70", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#CBA6F7", "#94E2D5", "#A6ADC8"].map { Color(hex: $0) }
    )

    static let oneDarkPro = TerminalTheme(
        id: "one-dark-pro", name: "One Dark Pro",
        background: Color(hex: "#21252B"), foreground: Color(hex: "#ABB2BF"),
        cursor: Color(hex: "#528BFF"), selection: Color(hex: "#3E4451").opacity(0.85), isDark: true,
        palette: ["#282C34", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#ABB2BF",
                  "#5C6370", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#FFFFFF"].map { Color(hex: $0) }
    )

    static let solarizedLight = TerminalTheme(
        id: "solarized-light", name: "Solarized Light",
        background: Color(hex: "#FDF6E3"), foreground: Color(hex: "#657B83"),
        cursor: Color(hex: "#268BD2"), selection: Color(hex: "#EEE8D5").opacity(0.95), isDark: false,
        palette: ["#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#EEE8D5",
                  "#002B36", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#FDF6E3"].map { Color(hex: $0) }
    )

    static let all: [TerminalTheme] = [.tokyoNight, .dracula, .catppuccinMocha, .oneDarkPro, .solarizedLight]
}

/// 终端主题的 UserDefaults 持久化与即时切换广播。
enum TerminalThemeStore {
    static let selectedIDKey = AppDefaults.Keys.terminalTheme
    static let didChangeNotification = Notification.Name("terminalThemeDidChange")

    static var currentID: String {
        UserDefaults.standard.string(forKey: selectedIDKey) ?? TerminalTheme.tokyoNight.id
    }

    static var current: TerminalTheme {
        TerminalTheme.all.first(where: { $0.id == currentID }) ?? .tokyoNight
    }

    static func select(_ id: String) {
        guard TerminalTheme.all.contains(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(id, forKey: selectedIDKey)
        NotificationCenter.default.post(name: didChangeNotification, object: id)
    }
}
