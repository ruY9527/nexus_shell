import XCTest
@testable import nexus_shell

final class LogTailerParserTests: XCTestCase {
    func testFilePathValidationAndQuoting() {
        XCTAssertFalse(LogTailerParser.isValidLogPath(""))
        XCTAssertFalse(LogTailerParser.isValidLogPath("var/log/syslog"))
        XCTAssertFalse(LogTailerParser.isValidLogPath("/var/log/a\nrm -rf /"))
        XCTAssertFalse(LogTailerParser.isValidLogPath("/var/log/a\0b"))
        XCTAssertTrue(LogTailerParser.isValidLogPath("/var/log/nginx/error.log"))

        let cmd = try? LogTailerParser.command(for: .file(path: "/var/log/app's.log"), lines: 5)
        XCTAssertEqual(cmd, "tail -n 20 -- '/var/log/app'\\''s.log' 2>&1")

        let clampedHigh = try? LogTailerParser.command(for: .file(path: "/var/log/syslog"), lines: 9999)
        XCTAssertEqual(clampedHigh, "tail -n 500 -- '/var/log/syslog' 2>&1")
    }

    func testJournaldValidationAndLineFiltering() {
        XCTAssertThrowsError(try LogTailerParser.command(for: .journald(unit: "nginx; id")))
        XCTAssertEqual(
            try LogTailerParser.command(for: .journald(unit: "nginx.service"), lines: 100),
            "journalctl -u nginx.service -n 100 --no-pager 2>&1"
        )

        let lines = LogTailerParser.splitLines("INFO ok\nERROR boom\nwarn retry\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(LogTailerParser.filterLines(lines, query: "error"), ["ERROR boom"])
        XCTAssertEqual(LogTailerParser.filterLines(lines, query: "   ").count, 3)
    }
}
