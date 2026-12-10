import XCTest
@testable import nexus_shell

final class HealthCheckServiceTests: XCTestCase {
    private let snapshotFixture = """
    @@NX_LOADAVG
    0.52 0.48 0.44 1/234 5678
    @@NX_UPTIME
    123456.78 987654.32
    @@NX_MEMINFO
    MemTotal:        3934884 kB
    MemAvailable:    2888500 kB
    @@NX_DISK
    /dev/sda1       20511312 2100000 17350000 11% /
    @@NX_NPROC
    4
    """

    // MARK: - 指标解析

    func testParseSnapshotReadsAllSections() {
        let snapshot = HealthCheckMetrics.parseSnapshot(snapshotFixture)
        XCTAssertEqual(snapshot.cpuCount, 4)
        XCTAssertEqual(snapshot.loadAverage1, 0.52, accuracy: 0.0001)
        XCTAssertEqual(snapshot.loadAverage5, 0.48, accuracy: 0.0001)
        XCTAssertEqual(snapshot.loadAverage15, 0.44, accuracy: 0.0001)
        XCTAssertEqual(snapshot.memoryTotalKB, 3_934_884)
        XCTAssertEqual(snapshot.memoryAvailableKB, 2_888_500)
        XCTAssertEqual(snapshot.rootDiskTotalKB, 20_511_312)
        XCTAssertEqual(snapshot.rootDiskUsedKB, 2_100_000)
        XCTAssertEqual(snapshot.uptimeSeconds, 123_456)
    }

    func testParseSnapshotFallsBackToMemFreeAndIgnoresGarbage() {
        let output = """
        @@NX_MEMINFO
        MemTotal: 1000 kB
        MemFree: 400 kB
        @@NX_LOADAVG
        not-a-number
        """
        let snapshot = HealthCheckMetrics.parseSnapshot(output)
        XCTAssertEqual(snapshot.memoryTotalKB, 1000)
        XCTAssertEqual(snapshot.memoryAvailableKB, 400)
        XCTAssertNil(snapshot.loadAverage1)
    }

    func testBuildMetricsMarksSeverityByThreshold() {
        var snapshot = SystemMetricsSnapshot()
        snapshot.cpuCount = 4
        snapshot.loadAverage1 = 8.0
        snapshot.memoryTotalKB = 1_000_000
        snapshot.memoryAvailableKB = 20_000
        snapshot.rootDiskTotalKB = 100
        snapshot.rootDiskUsedKB = 99
        snapshot.uptimeSeconds = 90_061

        let metrics = HealthCheckMetrics.buildMetrics(snapshot: snapshot, latencyMilliseconds: 2500)
        let byID = Dictionary(uniqueKeysWithValues: metrics.map { ($0.id, $0) })

        XCTAssertEqual(byID["latency"]?.severity, .critical)
        XCTAssertEqual(byID["cpu"]?.severity, .critical)
        XCTAssertEqual(byID["memory"]?.severity, .critical)
        XCTAssertEqual(byID["disk"]?.severity, .critical)
        XCTAssertEqual(byID["uptime"]?.severity, .ok)
        XCTAssertEqual(byID["uptime"]?.value, "1d 1h")
    }

    func testBuildMetricsHealthyCase() {
        let snapshot = HealthCheckMetrics.parseSnapshot(snapshotFixture)
        let metrics = HealthCheckMetrics.buildMetrics(snapshot: snapshot, latencyMilliseconds: 120)
        XCTAssertFalse(metrics.isEmpty)
        XCTAssertTrue(metrics.allSatisfy { $0.severity == .ok })
        XCTAssertEqual(metrics.first?.value, "120 ms")
    }

    func testMetricsOmittedWhenDataMissing() {
        let metrics = HealthCheckMetrics.buildMetrics(snapshot: SystemMetricsSnapshot(), latencyMilliseconds: 90)
        XCTAssertEqual(metrics.map(\.id), ["latency"])
    }

    // MARK: - 规则判定

    func testExitCodeRulePassesAndFails() {
        let pass = HealthCheckRule.Snapshot(id: UUID(), name: "nginx", command: "systemctl is-active nginx",
                                            kind: .exitCode, expectedValue: "0", timeoutSeconds: 8)
        XCTAssertTrue(HealthCheckService.judge(pass, exitCode: 0, output: "active").passed)
        XCTAssertFalse(HealthCheckService.judge(pass, exitCode: 3, output: "inactive").passed)
        XCTAssertFalse(HealthCheckService.judge(pass, exitCode: nil, output: "").passed)
    }

    func testContainsRuleIsCaseInsensitive() {
        let rule = HealthCheckRule.Snapshot(id: UUID(), name: "running", command: "systemctl status nginx",
                                            kind: .outputContains, expectedValue: "ACTIVE (RUNNING)", timeoutSeconds: 8)
        XCTAssertTrue(HealthCheckService.judge(rule, exitCode: 0, output: "service is active (running) since 1h").passed)
        XCTAssertFalse(HealthCheckService.judge(rule, exitCode: 0, output: "service is failed").passed)
    }

    func testRegexRuleMatchesAndRejectsInvalidPattern() {
        let rule = HealthCheckRule.Snapshot(id: UUID(), name: "containers", command: "docker ps",
                                            kind: .outputMatchesRegex, expectedValue: "^web-\\d+\\s+Up", timeoutSeconds: 8)
        XCTAssertTrue(HealthCheckService.judge(rule, exitCode: 0, output: "web-1  Up 3 hours").passed)
        XCTAssertFalse(HealthCheckService.judge(rule, exitCode: 0, output: "db-1  Up 3 hours").passed)

        let invalid = HealthCheckRule.Snapshot(id: UUID(), name: "bad", command: "true",
                                               kind: .outputMatchesRegex, expectedValue: "([", timeoutSeconds: 8)
        XCTAssertFalse(HealthCheckService.judge(invalid, exitCode: 0, output: "anything").passed)
    }

    func testWrapAppendsExitMarkerAndAvoidsDoubleTerminator() {
        XCTAssertEqual(
            HealthCheckService.wrap("uptime"),
            "{ uptime; } 2>&1; echo \"@@NX_EXIT:$?\""
        )
        XCTAssertEqual(
            HealthCheckService.wrap("uptime;"),
            "{ uptime; } 2>&1; echo \"@@NX_EXIT:$?\""
        )
        let piped = HealthCheckService.wrap("cat file | grep x")
        XCTAssertTrue(piped.hasPrefix("{ cat file | grep x; }"))
    }

    func testSplitExitStripsMarkerAndKeepsOutput() {
        let split = HealthCheckService.splitExit("line one\nline two\n@@NX_EXIT:1\n")
        XCTAssertEqual(split.exitCode, 1)
        XCTAssertEqual(split.output, "line one\nline two")

        let missing = HealthCheckService.splitExit("only output")
        XCTAssertNil(missing.exitCode)
        XCTAssertEqual(missing.output, "only output")
    }

    // MARK: - 结果状态

    func testStatusDerivedFromOutcomeAndMetrics() {
        let healthy = HealthCheckResult(
            id: UUID(), serverName: "web", checkedAt: Date(), latencyMilliseconds: 40,
            metrics: [HealthCheckMetric(id: "latency", title: "Latency", value: "40 ms", ratio: nil, severity: .ok)],
            ruleOutcomes: [HealthCheckRuleOutcome(id: UUID(), name: "ok", command: "true", passed: true,
                                                  detail: "", duration: 0.1, output: "")],
            errorMessage: nil, pendingHostKey: nil
        )
        XCTAssertEqual(healthy.status, .healthy)

        let failedRule = HealthCheckResult(
            id: UUID(), serverName: "web", checkedAt: Date(), latencyMilliseconds: 40,
            metrics: [], ruleOutcomes: [HealthCheckRuleOutcome(id: UUID(), name: "bad", command: "false",
                                                               passed: false, detail: "", duration: 0.1, output: "")],
            errorMessage: nil, pendingHostKey: nil
        )
        XCTAssertEqual(failedRule.status, .critical)
        XCTAssertTrue(failedRule.requiresAttention)

        let unreachable = HealthCheckResult.unreachable(id: UUID(), serverName: "db", message: "timeout")
        XCTAssertEqual(unreachable.status, .unreachable)
        XCTAssertTrue(unreachable.requiresAttention)
    }

    // MARK: - 并发上限

    actor PeakProbe {
        var active = 0
        var peak = 0
        func enter() { active += 1; peak = max(peak, active) }
        func exit() { active -= 1 }
    }

    func testHealthCheckPoolNeverExceedsFiveConcurrentWorkers() async {
        let probe = PeakProbe()
        let values = Array(0..<13)
        let limit = HealthCheckService.maximumConcurrency
        XCTAssertLessThanOrEqual(limit, 5)

        _ = await BatchCommandService.mapConcurrently(values: values, maximum: limit) { value in
            await probe.enter()
            try? await Task.sleep(for: .milliseconds(15))
            await probe.exit()
            return value
        }
        let peak = await probe.peak
        XCTAssertLessThanOrEqual(peak, 5)
    }
}
