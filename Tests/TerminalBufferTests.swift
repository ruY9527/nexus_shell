import XCTest
import SwiftUI
import UIKit
@testable import nexus_shell

/// 终端缓冲区测试：覆盖流式拼接、\r 覆写、\b 退格、清屏、清行、主题/字体、resize。
@MainActor
final class TerminalBufferTests: XCTestCase {

    func testAppendPlainText() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("hello")
        XCTAssertEqual(buffer.lines.first?.rawText, "hello")
    }

    func testCarriageReturnOverwrite() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("abc\rX")
        XCTAssertEqual(buffer.lines.first?.rawText, "Xbc")
    }

    func testBackspaceOverwrite() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("abc\u{08}Z")
        XCTAssertEqual(buffer.lines.first?.rawText, "abZ")
    }

    func testNewLineCreatesRows() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("one\ntwo\nthree")
        XCTAssertGreaterThanOrEqual(buffer.lines.count, 3)
        XCTAssertEqual(buffer.lines[0].rawText, "one")
        XCTAssertEqual(buffer.lines[1].rawText, "two")
        XCTAssertEqual(buffer.lines[2].rawText, "three")
    }

    func testEraseDisplayClearsContent() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("some text\u{1B}[2J")
        // 全屏清除后所有行的 rawText 都应为空
        XCTAssertTrue(buffer.lines.allSatisfy { $0.rawText.isEmpty })
    }

    func testEraseLineToEnd() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("abcdef\u{1B}[3D\u{1B}[K")
        // 光标回到第 3 列（0-based 3），清到行尾 => 剩 "abc"
        XCTAssertEqual(buffer.lines.first?.rawText, "abc")
    }

    func testSplitEscapeSequenceAcrossChunks() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("A\u{1B}[")
        buffer.appendOutput("31m")
        buffer.appendOutput("B")
        XCTAssertEqual(buffer.lines.first?.rawText, "AB")
    }

    func testOSCStripped() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("\u{1B}]0;title\u{07}visible")
        XCTAssertEqual(buffer.lines.first?.rawText, "visible")
    }

    func testApplyTheme() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("text")
        buffer.applyTheme(.dracula)
        XCTAssertEqual(buffer.theme.id, "dracula")
    }

    func testApplyFont() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("text")
        buffer.applyFont(name: "Courier", size: 20)
        XCTAssertEqual(buffer.fontName, "Courier")
        XCTAssertEqual(buffer.fontSize, 20)
    }

    func testClear() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("content\ntwo")
        buffer.clear()
        XCTAssertTrue(buffer.lines.isEmpty)
    }

    func testResizePreservesContent() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("hello world")
        buffer.resize(columns: 200, rows: 40)
        XCTAssertEqual(buffer.columns, 200)
        XCTAssertEqual(buffer.rows, 40)
        XCTAssertEqual(buffer.lines.first?.rawText, "hello world")
    }

    func testIncrementalRebuildPreservesUnchangedLineID() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("first\nsecond")
        let firstID = buffer.lines[0].id
        let secondID = buffer.lines[1].id

        buffer.appendOutput("!")
        XCTAssertEqual(buffer.lines[0].id, firstID)
        XCTAssertEqual(buffer.lines[1].id, secondID)
        XCTAssertEqual(buffer.lines[1].rawText, "second!")
    }

    func testReverseVideoUsesVisibleDefaultColors() {
        let buffer = TerminalBuffer()
        buffer.applyTheme(.tokyoNight)
        buffer.appendOutput("\u{1B}[7mX")

        let run = buffer.lines[0].attributedString.runs.first
        XCTAssertEqual(run?.foregroundColor?.hexString, TerminalTheme.tokyoNight.background.hexString)
        XCTAssertEqual(run?.backgroundColor?.hexString, TerminalTheme.tokyoNight.foreground.hexString)
    }

    func testDimPreservesOriginalColorAndReducesOpacity() {
        let buffer = TerminalBuffer()
        buffer.applyTheme(.tokyoNight)
        buffer.appendOutput("\u{1B}[31;2mX")

        guard let color = buffer.lines[0].attributedString.runs.first?.foregroundColor else {
            return XCTFail("Dim span should have a foreground color")
        }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        var expectedRed: CGFloat = 0
        var expectedGreen: CGFloat = 0
        var expectedBlue: CGFloat = 0
        var expectedAlpha: CGFloat = 0
        XCTAssertTrue(UIColor(TerminalTheme.tokyoNight.palette[1]).getRed(
            &expectedRed, green: &expectedGreen, blue: &expectedBlue, alpha: &expectedAlpha
        ))
        XCTAssertEqual(red, expectedRed, accuracy: 0.02)
        XCTAssertEqual(green, expectedGreen, accuracy: 0.02)
        XCTAssertEqual(blue, expectedBlue, accuracy: 0.02)
        XCTAssertEqual(alpha, 0.5, accuracy: 0.02)
    }

    func testScrollbackLimitTrimsGridAndRenderedLines() {
        let buffer = TerminalBuffer()
        buffer.resize(columns: 80, rows: 2)
        buffer.scrollbackLimit = 3

        for index in 0..<10 {
            buffer.appendOutput("line\(index)\n")
        }
        buffer.appendOutput("done")

        XCTAssertLessThanOrEqual(buffer.lines.count, 3)
        XCTAssertTrue(buffer.fullText.contains("done"))
        XCTAssertFalse(buffer.fullText.contains("line0"))
    }

    func testAlternateScreenRestoresMainScreen() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("main line\n")
        buffer.appendOutput("\u{1B}[?1049h")
        XCTAssertFalse(buffer.usesAlternateScreen)
        XCTAssertFalse(buffer.fullText.contains("main line"))
        buffer.appendOutput("alt line")
        XCTAssertEqual(buffer.lines.first?.rawText, "alt line")
        buffer.appendOutput("\u{1B}[?1049l")
        XCTAssertTrue(buffer.usesAlternateScreen)
        XCTAssertTrue(buffer.fullText.contains("main line"))
        XCTAssertFalse(buffer.fullText.contains("alt line"))
    }

    func testScrollRegionOnlyScrollsDeclaredRows() {
        let buffer = TerminalBuffer()
        buffer.resize(columns: 20, rows: 5)
        buffer.appendOutput("top\n")
        buffer.appendOutput("\u{1B}[2;3r\u{1B}[2;1H")
        buffer.appendOutput("A\nB\nC")
        XCTAssertEqual(buffer.lines[0].rawText, "top")
        XCTAssertEqual(buffer.lines[1].rawText, "B")
        XCTAssertEqual(buffer.lines[2].rawText, "C")
    }

    func testCursorStateIsExposed() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("abc\u{1B}[1;2H\u{1B}[?25l")
        XCTAssertEqual(buffer.cursorPosition.row, 0)
        XCTAssertEqual(buffer.cursorPosition.col, 1)
        XCTAssertFalse(buffer.isCursorVisible)
        buffer.appendOutput("\u{1B}[?25h")
        XCTAssertTrue(buffer.isCursorVisible)
    }

    func testSearchMatchesAreCaseInsensitive() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("Error: alpha\nOK\nerror: beta")
        XCTAssertEqual(buffer.searchMatches(for: "error"), [0, 2])
        XCTAssertEqual(buffer.searchMatches(for: "ERROR", caseSensitive: true), [])
        XCTAssertEqual(buffer.searchMatches(for: ""), [])
    }

    func testPlainTextExportCanFilterEmptyLines() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("one\n\ntwo")
        XCTAssertEqual(buffer.exportedText(includeEmptyLines: true), "one\n\ntwo")
        XCTAssertEqual(buffer.exportedText(includeEmptyLines: false), "one\ntwo")
    }

    func testEqualStyleCharactersShareOneSpan() {
        let buffer = TerminalBuffer()
        buffer.appendOutput("ABC")
        XCTAssertEqual(buffer.lines[0].attributedString.runs.count, 1)
    }
}
