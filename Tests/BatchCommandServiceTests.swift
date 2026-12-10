import XCTest
@testable import nexus_shell

final class BatchCommandServiceTests: XCTestCase {
    actor ConcurrencyProbe {
        var active = 0
        var peak = 0
        func enter() { active += 1; peak = max(peak, active) }
        func exit() { active -= 1 }
    }

    func testWorkerPoolNeverExceedsFiveAndPreservesOrder() async {
        let probe = ConcurrencyProbe()
        let values = Array(0..<17)
        let results = await BatchCommandService.mapConcurrently(values: values) { value in
            await probe.enter()
            try? await Task.sleep(for: .milliseconds(20))
            await probe.exit()
            return value * 2
        }
        let peak = await probe.peak
        XCTAssertLessThanOrEqual(peak, 5)
        XCTAssertEqual(results, values.map { $0 * 2 })
    }

    func testEmptyBatchReturnsEmptyResults() async {
        let results = await BatchCommandService.mapConcurrently(values: [Int]()) { $0 }
        XCTAssertTrue(results.isEmpty)
    }

    // MARK: - 批量预设

    func testPresetsAreUniqueAndWellFormed() {
        let presets = BatchCommandPreset.all
        XCTAssertFalse(presets.isEmpty)
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.command)).count, presets.count)
        for preset in presets {
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.command.isEmpty)
            XCTAssertFalse(preset.localizedTitle.isEmpty)
            XCTAssertEqual(preset.takesParameters, SnippetTemplateParser.isTemplate(preset.command))
        }
    }

    func testPresetWithPlaceholderNeedsParameters() {
        let preset = try? XCTUnwrap(BatchCommandPreset.preset(id: "syslog"))
        XCTAssertEqual(preset?.takesParameters, true)
        let rendered = SnippetTemplateParser.render(preset?.command ?? "", values: [:])
        XCTAssertEqual(rendered, "tail -n 50 /var/log/syslog")
        XCTAssertFalse(preset?.needsConfirmation ?? true)
    }

    func testDestructivePresetRequiresConfirmation() {
        let preset = BatchCommandPreset.preset(id: "service")
        XCTAssertEqual(preset?.needsConfirmation, true)
        XCTAssertEqual(preset?.takesParameters, true)
        // 非破坏性预设不需要二次确认
        XCTAssertEqual(BatchCommandPreset.preset(id: "uptime")?.needsConfirmation, false)
    }

    // MARK: - 报告与脱敏

    private func makeResults() -> [BatchCommandResult] {
        [
            BatchCommandResult(id: UUID(), serverName: "web-1", output: "up 3 days",
                               error: nil, duration: 0.42),
            BatchCommandResult(id: UUID(), serverName: "db | primary", output: "",
                               error: "Connection refused", duration: 1.5)
        ]
    }

    func testReportSummaryAndDetails() {
        let report = BatchReportBuilder.markdown(
            command: "uptime", runAt: Date(timeIntervalSince1970: 0), results: makeResults()
        )
        XCTAssertTrue(report.hasPrefix("# "))
        XCTAssertTrue(report.contains("`uptime`"))
        XCTAssertTrue(report.contains("web-1"))
        XCTAssertTrue(report.contains("db \\| primary"), "表格竖线必须转义")
        XCTAssertTrue(report.contains("up 3 days"))
        XCTAssertTrue(report.contains("Connection refused"))
        XCTAssertTrue(report.contains("0.42s"))
        // 报告不得包含服务器地址
        XCTAssertFalse(report.contains("@" ))
    }

    func testSanitizeRedactsCredentials() {
        let text = """
        password=hunter2
        AUTHORIZATION: Bearer abc.def
        export TOKEN=xyz
        -----BEGIN OPENSSH PRIVATE KEY-----
        b3BlbnNzaC1rZXk=
        -----END OPENSSH PRIVATE KEY-----
        """
        let sanitized = BatchReportBuilder.sanitize(text)
        XCTAssertFalse(sanitized.contains("hunter2"))
        XCTAssertFalse(sanitized.contains("abc.def"))
        XCTAssertFalse(sanitized.contains("xyz"))
        XCTAssertFalse(sanitized.contains("b3BlbnNzaC1rZXk="))
        XCTAssertTrue(sanitized.contains("password=[redacted]"))
        XCTAssertTrue(sanitized.lowercased().contains("[redacted private key]"))
    }

    func testSanitizeIsIdempotentAndKeepsNormalOutput() {
        let text = "Linux web-1 6.1.0 x86_64"
        XCTAssertEqual(BatchReportBuilder.sanitize(text), text)
        let once = BatchReportBuilder.sanitize("password=x")
        XCTAssertEqual(BatchReportBuilder.sanitize(once), once)
    }

    // MARK: - 结果筛选

    func testResultFilterMatching() {
        let results = makeResults()
        XCTAssertEqual(results.filter(BatchResultFilter.all.matches).count, 2)
        XCTAssertEqual(results.filter(BatchResultFilter.succeeded.matches).count, 1)
        XCTAssertEqual(results.filter(BatchResultFilter.failed.matches).count, 1)
        XCTAssertFalse(BatchResultFilter.allCases.contains { $0.title.isEmpty })
    }
}
