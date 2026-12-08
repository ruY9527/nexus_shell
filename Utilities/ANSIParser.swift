import SwiftUI

// MARK: - ANSI 颜色（含 256 色）

enum ANSIColor: Equatable {
    case standard(Int)          // 0..15，映射到当前主题的 16 色板
    case indexed(Int)           // 256 色索引 0..255
    case rgb(UInt8, UInt8, UInt8)
    case `default`

    /// 依据主题解析为具体 SwiftUI Color；越界索引安全钳位。
    func resolved(theme: TerminalTheme) -> Color {
        switch self {
        case .standard(let i):
            return theme.color(index: max(0, min(15, i)))
        case .indexed(let n):
            let idx = max(0, min(255, n))
            if idx < 16 {
                return theme.color(index: idx)
            } else if idx < 232 {
                // 6x6x6 色立方：levels = 0,95,135,175,215,255
                let v = idx - 16
                let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
                let r = levels[(v / 36) % 6]
                let g = levels[(v / 6) % 6]
                let b = levels[v % 6]
                return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
            } else {
                // 24 级灰度：8 + 10*(n-232)
                let gray = UInt8(8 + 10 * (idx - 232))
                return Color(red: Double(gray) / 255, green: Double(gray) / 255, blue: Double(gray) / 255)
            }
        case .rgb(let r, let g, let b):
            return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        case .default:
            return theme.foreground
        }
    }
}

// MARK: - 持久 SGR 样式状态

/// 终端的「当前图形 rendition」状态。跨 ESC、跨行、跨 chunk 持久保存，
/// 只在 SGR 0（或空 `ESC[m`）时整体重置。
struct ANSIStyle: Equatable {
    var foreground: ANSIColor = .default
    var background: ANSIColor = .default
    var isBold = false
    var isDim = false
    var isItalic = false
    var isUnderline = false
    var isBlink = false
    var isReverse = false
    var isStrikethrough = false

    mutating func reset() { self = ANSIStyle() }

    /// 应用一条 SGR 参数序列（SGR 0 会整体重置）。
    mutating func applySGR(_ codes: [Int]) {
        if codes.isEmpty || codes == [0] {
            reset()
            return
        }
        var i = 0
        while i < codes.count {
            switch codes[i] {
            case 0: reset()
            case 1: isBold = true
            case 2: isDim = true
            case 3: isItalic = true
            case 4: isUnderline = true
            case 5, 6: isBlink = true
            case 7: isReverse = true
            case 8: break // concealed，忽略
            case 9: isStrikethrough = true
            case 21, 22: isBold = false; isDim = false
            case 23: isItalic = false
            case 24: isUnderline = false
            case 25: isBlink = false
            case 27: isReverse = false
            case 29: isStrikethrough = false
            case 30...37: foreground = .standard(codes[i] - 30)
            case 38:
                // 38;5;n  → 256 色；38;2;r;g;b → RGB
                if i + 2 < codes.count, codes[i + 1] == 5 {
                    foreground = .indexed(codes[i + 2])
                    i += 2
                } else if i + 4 < codes.count, codes[i + 1] == 2 {
                    let r = UInt8(clamping: codes[i + 2])
                    let g = UInt8(clamping: codes[i + 3])
                    let b = UInt8(clamping: codes[i + 4])
                    foreground = .rgb(r, g, b)
                    i += 4
                }
            case 39: foreground = .default
            case 40...47: background = .standard(codes[i] - 40)
            case 48:
                if i + 2 < codes.count, codes[i + 1] == 5 {
                    background = .indexed(codes[i + 2])
                    i += 2
                } else if i + 4 < codes.count, codes[i + 1] == 2 {
                    let r = UInt8(clamping: codes[i + 2])
                    let g = UInt8(clamping: codes[i + 3])
                    let b = UInt8(clamping: codes[i + 4])
                    background = .rgb(r, g, b)
                    i += 4
                }
            case 49: background = .default
            case 90...97: foreground = .standard(codes[i] - 90 + 8)
            case 100...107: background = .standard(codes[i] - 100 + 8)
            default: break
            }
            i += 1
        }
    }
}

// MARK: - 单个带样式字符 / 行

struct ANSICell {
    var character: Character
    var style: ANSIStyle
}

/// 终端渲染令牌：解析器输出，终端缓冲区消费并作用于屏幕网格。
enum ANSIToken: Equatable {
    case character(Character)
    case newLine
    case carriageReturn
    case backspace
    case tab
    case sgr([Int])
    case eraseDisplay(Int)      // ESC[nJ
    case eraseLine(Int)         // ESC[nK
    case cursorUp(Int)
    case cursorDown(Int)
    case cursorForward(Int)
    case cursorBack(Int)
    case cursorPosition(row: Int, col: Int) // ESC[row;colH / f
    case alternateScreen(enabled: Bool)     // CSI ?1049h / CSI ?1049l
    case setScrollRegion(top: Int, bottom: Int) // CSI top;bottom r (DECSTBM)，bottom=0 表示屏幕底部
    case cursorVisible(Bool)                // CSI ?25h / CSI ?25l
}

// MARK: - 流式 ANSI 状态机

/// 有状态解析器：跨 chunk 缓冲不完整的 ESC/CSI/OSC 序列。
/// 一次性把输入字节流转成令牌序列，调用方把令牌作用到屏幕。
struct ANSIStreamParser {
    private enum State {
        case text
        case escape              // 收到 ESC，等待下一个字符
        case csi                 // 收到 ESC[ ，等待参数与终结字母
        case string              // 收到 OSC/DCS 字符串序列，等待 BEL 或 ST
        case stringEscape        // 字符串序列中收到 ESC，等待 ST 的 '\'
    }

    private var state: State = .text
    private var csiParameters = ""

    /// 输入一个数据块，返回解析出的令牌。末尾孤立的 ESC 序列会被缓冲，等下一块补全。
    mutating func feed(_ text: String) -> [ANSIToken] {
        var tokens: [ANSIToken] = []
        for ch in text {
            switch state {
            case .text:
                switch ch {
                case "\u{1B}":
                    state = .escape
                case "\r":
                    tokens.append(.carriageReturn)
                case "\n":
                    tokens.append(.newLine)
                case "\u{08}":
                    tokens.append(.backspace)
                case "\t":
                    tokens.append(.tab)
                default:
                    tokens.append(.character(ch))
                }

            case .escape:
                switch ch {
                case "[":
                    csiParameters = ""
                    state = .csi
                case "]", "P", "X", "^", "_":
                    // OSC / DCS / SOS / PM / APC：整段字符串，直到 BEL 或 ST 结束，期间全部丢弃
                    state = .string
                default:
                    // 其它 ESC 组合（如 ESC c 复位）忽略，直接回文本态
                    state = .text
                }

            case .csi:
                if ch.isLetter || ch == "@" || ch == "`" || ch == "~" {
                    tokens.append(contentsOf: csiToken(final: ch, raw: csiParameters))
                    csiParameters = ""
                    state = .text
                } else if ch.isNumber || ch == ";" || ch == "?" || ch == ">" || ch == ":" {
                    csiParameters.append(ch)
                } else {
                    // 未知中间字节，忽略该序列
                    csiParameters = ""
                    state = .text
                }

            case .string:
                // OSC/DCS 以 BEL(0x07) 或 ESC \ (ST) 结束；整段丢弃，不打印乱码。
                if ch == "\u{07}" {
                    state = .text
                } else if ch == "\u{1B}" {
                    state = .stringEscape
                }

            case .stringEscape:
                // 等待 ST 的收尾符 '\'；若不是，则仍在字符串序列中继续丢弃
                state = (ch == "\\") ? .text : .string
            }
        }
        return tokens
    }

    /// 把 CSI 参数转换为令牌。未知终结符忽略。
    private func csiToken(final ch: Character, raw: String) -> [ANSIToken] {
        let isPrivate = raw.hasPrefix("?")
        let clean = isPrivate ? String(raw.dropFirst()) : raw
        var params = clean.split(separator: ";").map { Int($0) ?? 0 }
        if params.isEmpty { params = [0] }

        // DEC Private Mode：SET(h) / RESET(l)。只识别需要的模式，其它静默忽略。
        if isPrivate && (ch == "h" || ch == "l") {
            let enabled = ch == "h"
            switch params[0] {
            case 1049: return [.alternateScreen(enabled: enabled)]
            case 25: return [.cursorVisible(enabled: enabled)]
            default: return []
            }
        }

        let first = params[0]
        switch ch {
        case "m": return [.sgr(params)]
        case "J": return [.eraseDisplay(first)]
        case "K": return [.eraseLine(first)]
        case "A": return [.cursorUp(max(1, first))]
        case "B": return [.cursorDown(max(1, first))]
        case "C": return [.cursorForward(max(1, first))]
        case "D": return [.cursorBack(max(1, first))]
        case "H", "f":
            let row = params.count > 0 ? params[0] : 1
            let col = params.count > 1 ? params[1] : 1
            return [.cursorPosition(row: max(1, row), col: max(1, col))]
        case "r":
            let top = params.count > 0 ? params[0] : 1
            let bottom = params.count > 1 ? params[1] : 0
            return [.setScrollRegion(top: max(1, top), bottom: max(0, bottom))]
        default: return []
        }
    }

    /// 强制结束当前未完成的序列。正常流式传输无需调用（状态本身跨 chunk 保留）；
    /// 仅在明确断开连接时调用，未完成的 CSI/ESC 直接丢弃，避免误应用样式。
    mutating func flush() -> [ANSIToken] {
        state = .text
        csiParameters = ""
        return []
    }
}
