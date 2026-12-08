import Foundation
import SwiftUI

struct TerminalLine: Identifiable {
    let id: UUID
    var attributedString: AttributedString
    var rawText: String
    var timestamp: Date

    init(id: UUID = UUID(), attributedString: AttributedString, rawText: String, timestamp: Date = Date()) {
        self.id = id
        self.attributedString = attributedString
        self.rawText = rawText
        self.timestamp = timestamp
    }
}

/// 终端缓冲区：维护一个字符网格（screen grid），把 ANSI 令牌作用到网格上，
/// 再把网格行转成可渲染的 TerminalLine。这样 \r 覆写、\b 退格、清屏、清行都能正确工作。
@MainActor
@Observable
final class TerminalBuffer {
    var lines: [TerminalLine] = []
    var scrollbackLimit: Int = 10000
    var columns: Int = 80
    var rows: Int = 24

    /// 主题（可即时切换，切换后重建所有行的属性字符串）
    var theme: TerminalTheme = TerminalThemeStore.current
    /// 当前字体配置：内嵌到 AttributedString，避免硬编码字号覆盖外层 .font 导致字体失效
    var fontName: String = "Menlo"
    var fontSize: Double = 14

    /// 屏幕网格：每个 cell 含字符与样式
    var grid: [[ANSICell]] = []
    private var currentStyle = ANSIStyle()
    var cursorRow = 0
    var cursorCol = 0
    private var parser = ANSIStreamParser()
    /// 记录曾经出现过的最大行号，用于把「有内容的行」渲染出来
    var usedRows = 0
    /// 单次输入中发生变化的网格行；渲染后清空，未变行保留原 TerminalLine.id。
    var dirtyRows: Set<Int> = []

    // Alternate Screen 与滚动区域
    private var mainGrid: [[ANSICell]] = []
    private var mainLines: [TerminalLine] = []
    private var mainCursorRow = 0
    private var mainCursorCol = 0
    private var mainUsedRows = 0
    private var isAlternateScreen = false
    private var scrollTop = 0
    /// 0 表示滚动到屏幕底部（默认全屏，不裁剪历史）。
    private var scrollBottom = 0

    /// 当前光标坐标（0-based），供 UI 绘制可见光标。
    var cursorPosition: (row: Int, col: Int) { (cursorRow, cursorCol) }
    var isCursorVisible = true
    var usesAlternateScreen: Bool { isAlternateScreen }

    init() {
        rebuildGrid(columns: columns, rows: rows)
    }

    // MARK: - 输入

    func appendOutput(_ text: String) {
        let tokens = parser.feed(text)
        apply(tokens)
        trimGridToScrollbackLimit()
        rebuildDirtyLines()
    }

    func flush() {
        let tokens = parser.flush()
        if !tokens.isEmpty {
            apply(tokens)
            trimGridToScrollbackLimit()
            rebuildDirtyLines()
        }
    }

    func clear() {
        rebuildGrid(columns: columns, rows: rows)
        currentStyle = ANSIStyle()
        scrollTop = 0
        scrollBottom = 0
        lines = []
    }

    // MARK: - 网格操作

    func rebuildGrid(columns cols: Int, rows r: Int) {
        let emptyLine = Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: cols)
        grid = Array(repeating: emptyLine, count: r)
        cursorRow = 0
        cursorCol = 0
        usedRows = 0
        dirtyRows.removeAll()
    }

    func ensureRow(_ row: Int) {
        while grid.count <= row {
            grid.append(Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: columns))
        }
        let line = grid[row]
        if line.count < columns {
            grid[row] = line + Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: columns - line.count)
        }
    }

    private func apply(_ tokens: [ANSIToken]) {
        for token in tokens {
            switch token {
            case .character(let ch):
                ensureRow(cursorRow)
                if cursorCol >= columns { lineFeed() }
                ensureRow(cursorRow)
                grid[cursorRow][cursorCol] = ANSICell(character: ch, style: currentStyle)
                dirtyRows.insert(cursorRow)
                cursorCol += 1
                usedRows = max(usedRows, cursorRow + 1)

            case .newLine:
                lineFeed()

            case .carriageReturn:
                cursorCol = 0

            case .backspace:
                cursorCol = max(0, cursorCol - 1)

            case .tab:
                let next = ((cursorCol / 8) + 1) * 8
                cursorCol = min(next, columns)

            case .sgr(let codes):
                currentStyle.applySGR(codes)

            case .eraseDisplay(let mode):
                // 0=从光标到末尾，1=从开头到光标，2=全屏；3=清滚动缓冲（本实现清空网格）
                switch mode {
                case 0:
                    eraseLine(mode: 0)
                    for r in (cursorRow + 1)..<grid.count { clearRow(r) }
                case 1:
                    for r in 0..<cursorRow { clearRow(r) }
                    eraseLine(mode: 1)
                case 2, 3:
                    for r in 0..<grid.count { clearRow(r) }
                    cursorRow = 0
                    cursorCol = 0
                    usedRows = 0
                default: break
                }

            case .eraseLine(let mode):
                eraseLine(mode: mode)

            case .cursorUp(let n):
                cursorRow = max(0, cursorRow - n)

            case .cursorDown(let n):
                cursorRow += n
                ensureRow(cursorRow)

            case .cursorForward(let n):
                cursorCol = min(columns, cursorCol + n)

            case .cursorBack(let n):
                cursorCol = max(0, cursorCol - n)

            case .cursorPosition(let row, let col):
                cursorRow = max(0, row - 1)
                cursorCol = max(0, col - 1)
                ensureRow(cursorRow)
                usedRows = max(usedRows, cursorRow + 1)

            case .alternateScreen(let enabled):
                setAlternateScreen(enabled)

            case .setScrollRegion(let top, let bottom):
                applyScrollRegion(top: top, bottom: bottom)

            case .cursorVisible(let visible):
                isCursorVisible = visible
            }
        }
    }

    /// ESC[nK：0=光标到行尾，1=行首到光标，2=整行
    func eraseLine(mode: Int) {
        ensureRow(cursorRow)
        switch mode {
        case 0:
            for c in cursorCol..<columns {
                grid[cursorRow][c] = ANSICell(character: " ", style: ANSIStyle())
            }
            dirtyRows.insert(cursorRow)
        case 1:
            for c in 0...min(cursorCol, columns - 1) {
                grid[cursorRow][c] = ANSICell(character: " ", style: ANSIStyle())
            }
            dirtyRows.insert(cursorRow)
        case 2:
            clearRow(cursorRow)
        default: break
        }
    }

    func clearRow(_ row: Int) {
        guard row >= 0, row < grid.count else { return }
        grid[row] = Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: columns)
        dirtyRows.insert(row)
    }


    // MARK: - 渲染

    private var visibleRowCount: Int {
        max(usedRows, min(rows, grid.count))
    }

    /// 只重建脏行；新增/移除可见行时才改变 lines 的数量。
    func rebuildDirtyLines() {
        synchronizeLineCount()
        for row in dirtyRows where row >= 0 && row < lines.count {
            let previous = lines[row]
            lines[row] = makeLine(row: row, id: previous.id, timestamp: previous.timestamp)
        }
        dirtyRows.removeAll()
    }

    func synchronizeLineCount() {
        let count = visibleRowCount
        if lines.count < count {
            for row in lines.count..<count {
                lines.append(makeLine(row: row))
            }
        } else if lines.count > count {
            lines.removeLast(lines.count - count)
        }
    }

    /// 主题、字体和尺寸变化需要全量重建，但已有行仍保留稳定 ID 与时间戳。
    func rebuildAllLines() {
        let count = visibleRowCount
        var rebuilt: [TerminalLine] = []
        rebuilt.reserveCapacity(count)
        for row in 0..<count {
            if row < lines.count {
                let previous = lines[row]
                rebuilt.append(makeLine(row: row, id: previous.id, timestamp: previous.timestamp))
            } else {
                rebuilt.append(makeLine(row: row))
            }
        }
        lines = rebuilt
        dirtyRows.removeAll()
    }

    func makeLine(row: Int, id: UUID = UUID(), timestamp: Date = Date()) -> TerminalLine {
        let rowCells = grid[row]
        guard let lastNonSpace = rowCells.lastIndex(where: { $0.character != " " }) else {
            return TerminalLine(id: id, attributedString: AttributedString(), rawText: "", timestamp: timestamp)
        }

        var rawText = ""
        var attributed = AttributedString()
        var start = 0
        while start <= lastNonSpace {
            let style = rowCells[start].style
            var end = start + 1
            while end <= lastNonSpace && rowCells[end].style == style {
                end += 1
            }

            let span = rowCells[start..<end].map { String($0.character) }.joined()
            rawText.append(span)
            attributed.append(buildAttributed(span, style: style))
            start = end
        }
        return TerminalLine(id: id, attributedString: attributed, rawText: rawText, timestamp: timestamp)
    }



    /// 切换主题后即时刷新所有行
    func applyTheme(_ newTheme: TerminalTheme) {
        theme = newTheme
        rebuildAllLines()
    }

    /// 字体变化后即时刷新（让字号/字体族真正生效）
    func applyFont(name: String, size: Double) {
        fontName = name
        fontSize = size
        rebuildAllLines()
    }

    // MARK: - 派生

    var fullText: String {
        lines.map(\.rawText).joined(separator: "\n")
    }

    var fullAttributedString: AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            result.append(line.attributedString)
            if index < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    var lineCount: Int { lines.count }

    func resize(columns newCols: Int, rows newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        if newCols != columns || newRows != rows {
            columns = newCols
            rows = newRows
            // 保留网格内容，按新宽度重排
            var newGrid: [[ANSICell]] = []
            for oldRow in grid {
                var newRow = oldRow
                if newRow.count > newCols {
                    newRow = Array(newRow.prefix(newCols))
                } else if newRow.count < newCols {
                    newRow += Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: newCols - newRow.count)
                }
                newGrid.append(newRow)
            }
            grid = newGrid
            cursorCol = min(cursorCol, newCols - 1)
            rebuildAllLines()
        }
    }
}
