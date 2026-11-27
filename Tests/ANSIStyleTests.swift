import XCTest
@testable import nexus_shell

/// ANSI SGR 持久样式状态测试：覆盖开/关、256 色、RGB 钳位、反显/暗色。
final class ANSIStyleTests: XCTestCase {

    func testBoldAndColor() {
        var style = ANSIStyle()
        style.applySGR([1, 31])
        XCTAssertTrue(style.isBold)
        XCTAssertEqual(style.foreground, .standard(1))
    }

    func testReset() {
        var style = ANSIStyle()
        style.applySGR([1, 4, 31])
        style.applySGR([0])
        XCTAssertFalse(style.isBold)
        XCTAssertFalse(style.isUnderline)
        XCTAssertEqual(style.foreground, .default)
    }

    func testEmptySGRResets() {
        var style = ANSIStyle()
        style.applySGR([1, 31])
        style.applySGR([])
        XCTAssertFalse(style.isBold)
    }

    func testIndexed256Color() {
        var style = ANSIStyle()
        style.applySGR([38, 5, 200])
        XCTAssertEqual(style.foreground, .indexed(200))
    }

    func testRGBColor() {
        var style = ANSIStyle()
        style.applySGR([38, 2, 10, 20, 30])
        XCTAssertEqual(style.foreground, .rgb(10, 20, 30))
    }

    func testRGBClamping() {
        var style = ANSIStyle()
        // 超出 UInt8 的负值与超限值都应被钳位而非崩溃
        style.applySGR([38, 2, -5, 300, 128])
        XCTAssertEqual(style.foreground, .rgb(0, 255, 128))
    }

    func testBrightColors() {
        var style = ANSIStyle()
        style.applySGR([91]) // bright red = standard 9
        XCTAssertEqual(style.foreground, .standard(9))
        style.applySGR([101]) // bright red background
        XCTAssertEqual(style.background, .standard(9))
    }

    func testReverseAndDim() {
        var style = ANSIStyle()
        style.applySGR([2, 7])
        XCTAssertTrue(style.isDim)
        XCTAssertTrue(style.isReverse)
        style.applySGR([27])
        XCTAssertFalse(style.isReverse)
    }
}
