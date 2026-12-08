import XCTest
@testable import nexus_shell

/// ANSI 流式解析器测试：覆盖控制字符、CSI、SGR、OSC 剥离、持久状态机。
final class ANSIParserTests: XCTestCase {

    // MARK: - 控制字符

    func testFeedPlainCharacters() {
        var parser = ANSIStreamParser()
        let tokens = parser.feed("hello")
        let chars = tokens.compactMap { token -> Character? in
            if case .character(let c) = token { return c }
            return nil
        }
        XCTAssertEqual(String(chars), "hello")
    }

    func testControlCharactersBecomeTokens() {
        var parser = ANSIStreamParser()
        let tokens = parser.feed("a\r\nb\tc\u{08}")
        XCTAssertEqual(tokens.count, 6)
        XCTAssertTrue(tokens.contains(.carriageReturn))
        XCTAssertTrue(tokens.contains(.newLine))
        XCTAssertTrue(tokens.contains(.tab))
        XCTAssertTrue(tokens.contains(.backspace))
    }

    // MARK: - CSI / SGR

    func testSGRParsing() {
        var parser = ANSIStreamParser()
        let tokens = parser.feed("\u{1B}[1;31mRed")
        var foundSGR: [Int]?
        for token in tokens {
            if case .sgr(let codes) = token { foundSGR = codes }
        }
        XCTAssertEqual(foundSGR, [1, 31])
    }

    func testEraseDisplayAndLine() {
        var parser = ANSIStreamParser()
        let clear = parser.feed("\u{1B}[2J")
        XCTAssertEqual(clear.count, 1)
        if case .eraseDisplay(let mode) = clear[0] { XCTAssertEqual(mode, 2) }
        else { XCTFail("期望 eraseDisplay 令牌") }

        let eraseLine = parser.feed("\u{1B}[K")
        XCTAssertEqual(eraseLine.count, 1)
        if case .eraseLine(let mode) = eraseLine[0] { XCTAssertEqual(mode, 0) }
        else { XCTFail("期望 eraseLine 令牌") }
    }

    func testCursorPosition() {
        var parser = ANSIStreamParser()
        let tokens = parser.feed("\u{1B}[10;5H")
        XCTAssertEqual(tokens.count, 1)
        if case .cursorPosition(let row, let col) = tokens[0] {
            XCTAssertEqual(row, 10)
            XCTAssertEqual(col, 5)
        } else { XCTFail("期望 cursorPosition 令牌") }
    }

    // MARK: - 跨 chunk 状态机

    func testSplitEscapeSequenceAcrossChunks() {
        var parser = ANSIStreamParser()
        // 人为把 CSI 拆成三个 chunk
        _ = parser.feed("A\u{1B}[")
        _ = parser.feed("31")
        let tail = parser.feed("mB")
        var foundSGR: [Int]?
        var chars = ""
        for token in tail {
            if case .sgr(let codes) = token { foundSGR = codes }
            if case .character(let c) = token { chars.append(c) }
        }
        XCTAssertEqual(foundSGR, [31])
        XCTAssertEqual(chars, "B")
    }

    func testTrailingEscapeBuffered() {
        var parser = ANSIStreamParser()
        let first = parser.feed("text\u{1B}")
        XCTAssertFalse(first.contains { if case .character(let c) = $0 { return c == "\u{1B}" }; return false })
        let second = parser.feed("[2J")
        XCTAssertTrue(second.contains { if case .eraseDisplay = $0 { return true }; return false })
    }

    func testOSCWindowTitleStripped() {
        var parser = ANSIStreamParser()
        // OSC 0 ; title BEL —— 整段应被丢弃，不产生可见字符
        let tokens = parser.feed("\u{1B}]0;my-title\u{07}visible")
        var chars = ""
        for token in tokens {
            if case .character(let c) = token { chars.append(c) }
        }
        XCTAssertEqual(chars, "visible")
    }

    func testOSCWithStringTerminatorStripped() {
        var parser = ANSIStreamParser()
        let tokens = parser.feed("\u{1B}]0;title\u{1B}\\done")
        var chars = ""
        for token in tokens {
            if case .character(let c) = token { chars.append(c) }
        }
        XCTAssertEqual(chars, "done")
    }

    func testAlternateScreenAndCursorVisibility() {
        var parser = ANSIStreamParser()
        let enter = parser.feed("\u{1B}[?1049h\u{1B}[?25l")
        XCTAssertTrue(enter.contains { if case .alternateScreen(let enabled) = $0 { return enabled }; return false })
        XCTAssertTrue(enter.contains { if case .cursorVisible(let visible) = $0 { return !visible }; return false })
        let exit = parser.feed("\u{1B}[?1049l\u{1B}[?25h")
        XCTAssertTrue(exit.contains { if case .alternateScreen(let enabled) = $0 { return !enabled }; return false })
        XCTAssertTrue(exit.contains { if case .cursorVisible(let visible) = $0 { return visible }; return false })
    }

    func testScrollRegionAndSplitPrivateSequence() {
        var parser = ANSIStreamParser()
        _ = parser.feed("\u{1B}[2;1")
        let tokens = parser.feed("0r")
        XCTAssertTrue(tokens.contains { if case .setScrollRegion(let top, let bottom) = $0 { return top == 2 && bottom == 10 }; return false })
    }

    func testFlushResetsState() {
        var parser = ANSIStreamParser()
        _ = parser.feed("\u{1B}[31")
        XCTAssertEqual(parser.flush(), [])
        // flush 后应回到文本态
        let after = parser.feed("x")
        XCTAssertTrue(after.contains { if case .character(let c) = $0 { return c == "x" }; return false })
    }
}
