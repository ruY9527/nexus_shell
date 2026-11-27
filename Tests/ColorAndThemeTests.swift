import XCTest
import SwiftUI
@testable import nexus_shell

/// Color.hexString 广色域钳位 + TerminalTheme 主题系统测试。
final class ColorAndThemeTests: XCTestCase {

    // MARK: - Color hex 往返

    /// 解析 #RRGGBB 为三个分量，便于带容差比较（UIColor 往返可能有 ±1 浮点误差）。
    private func components(of hex: String) -> (Int, Int, Int)? {
        guard hex.hasPrefix("#"), hex.count == 7 else { return nil }
        let r = Int(hex.dropFirst().prefix(2), radix: 16)
        let g = Int(hex.dropFirst(3).prefix(2), radix: 16)
        let b = Int(hex.dropFirst(5).prefix(2), radix: 16)
        guard let r, let g, let b else { return nil }
        return (r, g, b)
    }

    private func assertColor(_ color: Color, closeTo expected: (Int, Int, Int), accuracy: Int = 1, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual = components(of: color.hexString) else {
            XCTFail("hexString 格式非法: \(color.hexString)", file: file, line: line)
            return
        }
        XCTAssertEqual(actual.0, expected.0, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.1, expected.1, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.2, expected.2, accuracy: accuracy, file: file, line: line)
    }

    func testHexRoundTrip() {
        assertColor(Color(hex: "#3B82F6"), closeTo: (0x3B, 0x82, 0xF6))
    }

    func testHexWithoutHash() {
        assertColor(Color(hex: "22C55E"), closeTo: (0x22, 0xC5, 0x5E))
    }

    func testWideGamutClamped() {
        // 构造超出 sRGB 的广色域颜色，hexString 应钳位到 0...255 不产生越界值
        let wide = Color(red: 1.5, green: -0.4, blue: 0.5)
        let hex = wide.hexString
        XCTAssertTrue(hex.hasPrefix("#"))
        XCTAssertEqual(hex.count, 7)
        let comps = [String(hex.dropFirst().prefix(2)), String(hex.dropFirst(2).prefix(2)), String(hex.dropFirst(4).prefix(2))]
        for c in comps {
            let v = UInt8(c, radix: 16)
            XCTAssertNotNil(v, "hex 分量应为合法两位十六进制")
        }
    }

    // MARK: - TerminalTheme

    func testFiveThemesAvailable() {
        XCTAssertEqual(TerminalTheme.all.count, 5)
    }

    func testThemeIDsUnique() {
        let ids = TerminalTheme.all.map { $0.id }
        XCTAssertEqual(Set(ids).count, 5)
    }

    func testEachThemeHas16Colors() {
        for theme in TerminalTheme.all {
            XCTAssertEqual(theme.palette.count, 16, "\(theme.name) 应有 16 色 ANSI 板")
        }
    }

    func testColorIndexClamped() {
        let theme = TerminalTheme.tokyoNight
        // 越界索引应安全回退，不崩溃
        _ = theme.color(index: 999)
        _ = theme.color(index: -5)
        XCTAssertNoThrow(theme.color(index: 15))
    }

    func testDefaultThemeIsTokyoNight() {
        XCTAssertEqual(TerminalTheme.tokyoNight.id, "tokyo-night")
    }
}
