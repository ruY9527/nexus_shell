import Foundation
import SwiftUI

/// Alternate Screen、滚动区域与样式渲染：与主缓冲区共享网格状态。
extension TerminalBuffer {
    func setAlternateScreen(_ enabled: Bool) {
        guard enabled != isAlternateScreen else { return }
        if enabled {
            mainGrid = grid
            mainLines = lines
            mainCursorRow = cursorRow
            mainCursorCol = cursorCol
            mainUsedRows = usedRows
            grid = Array(
                repeating: Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: columns),
                count: max(1, rows)
            )
            lines = []
            cursorRow = 0
            cursorCol = 0
            usedRows = 0
            dirtyRows.removeAll()
        } else {
            if mainGrid.isEmpty {
                rebuildGrid(columns: columns, rows: rows)
                lines = []
            } else {
                grid = mainGrid
                lines = mainLines
                cursorRow = min(mainCursorRow, max(0, grid.count - 1))
                cursorCol = min(mainCursorCol, max(0, columns - 1))
                usedRows = mainUsedRows
            }
            mainGrid = []
            mainLines = []
            rebuildAllLines()
        }
        isAlternateScreen = enabled
    }

    func applyScrollRegion(top: Int, bottom: Int) {
        let maximumBottom = max(1, rows)
        guard top > 0, top < maximumBottom,
              bottom == 0 || (bottom > top && bottom <= maximumBottom) else {
            scrollTop = 0
            scrollBottom = 0
            return
        }
        scrollTop = top - 1
        scrollBottom = bottom == 0 ? 0 : bottom - 1
    }

    /// 换行：自定义滚动区域内滚动该区域，否则保留历史行继续向下扩展。
    func lineFeed() {
        if scrollBottom > 0, cursorRow >= effectiveBottom {
            scrollRegionUp()
        } else {
            cursorRow += 1
            ensureRow(cursorRow)
        }
        cursorCol = 0
        usedRows = max(usedRows, cursorRow)
    }

    private var effectiveBottom: Int {
        scrollBottom > 0 && scrollBottom < grid.count ? scrollBottom : max(0, grid.count - 1)
    }

    private func scrollRegionUp() {
        guard grid.count > 0 else { return }
        let top = max(0, min(scrollTop, grid.count - 1))
        let bottom = min(effectiveBottom, grid.count - 1)
        guard bottom >= top else { return }
        grid.remove(at: top)
        grid.insert(
            Array(repeating: ANSICell(character: " ", style: ANSIStyle()), count: columns),
            at: bottom
        )
        for row in top...bottom { dirtyRows.insert(row) }
    }

    /// 网格与渲染行共用同一个裁剪边界，避免行号与游标在滚动后错位。
    func trimGridToScrollbackLimit() {
        let overflow = grid.count - max(1, scrollbackLimit)
        guard overflow > 0 else { return }

        grid.removeFirst(overflow)
        cursorRow = max(0, cursorRow - overflow)
        usedRows = max(0, usedRows - overflow)
        if !lines.isEmpty {
            lines.removeFirst(min(overflow, lines.count))
        }
        dirtyRows = Set(dirtyRows.compactMap { row in
            let shifted = row - overflow
            return shifted >= 0 ? shifted : nil
        })
    }


    func buildAttributed(_ text: String, style: ANSIStyle) -> AttributedString {
        var result = AttributedString(text)

        // 先解析实际颜色再反色，确保默认前景/背景交换后仍形成可见反差。
        let normalForeground = style.foreground == .default
            ? theme.foreground
            : style.foreground.resolved(theme: theme)
        let normalBackground = style.background == .default
            ? theme.background
            : style.background.resolved(theme: theme)
        let foreground = style.isReverse ? normalBackground : normalForeground
        let background = style.isReverse ? normalForeground : normalBackground

        result.foregroundColor = style.isDim ? foreground.opacity(0.5) : foreground
        if style.isReverse || style.background != .default {
            result.backgroundColor = background
        }

        var font: Font
        if fontName == "SF Mono" {
            font = .system(size: fontSize, design: .monospaced)
        } else {
            font = .custom(fontName, size: fontSize)
        }
        if style.isBold { font = font.bold() }
        if style.isItalic { font = font.italic() }
        result.font = font
        if style.isUnderline { result.underlineStyle = .single }
        if style.isStrikethrough { result.strikethroughStyle = .single }
        return result
    }
}
