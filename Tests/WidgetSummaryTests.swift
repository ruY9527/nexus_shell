import XCTest
@testable import nexus_shell

/// App Group 只读摘要的序列化、向前兼容与「绝不携带凭据」断言。
@MainActor
final class WidgetSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeSummary() -> WidgetSummary {
        WidgetSummary(
            generatedAt: now,
            servers: [
                WidgetServerSummary(id: UUID(), name: "Alpha", status: "healthy", lastConnectedAt: now),
                WidgetServerSummary(id: UUID(), name: "Beta", status: "critical", lastConnectedAt: nil)
            ],
            healthyCount: 1,
            warningCount: 0,
            criticalCount: 1,
            unreachableCount: 0,
            lastHealthCheckAt: now
        )
    }

    func testEncodeDecodeRoundTrip() throws {
        let summary = makeSummary()
        let data = try WidgetSharedStore.encode(summary)
        let restored = try XCTUnwrap(WidgetSharedStore.decode(data))
        XCTAssertEqual(restored, summary)
        XCTAssertEqual(restored.schemaVersion, WidgetSummary.currentSchemaVersion)
    }

    func testDecodeFallsBackForMissingOptionalFields() throws {
        let json = #"{"generatedAt":"2023-11-14T22:13:20Z","servers":[]}"#
        let restored = try XCTUnwrap(WidgetSharedStore.decode(Data(json.utf8)))
        XCTAssertEqual(restored.schemaVersion, WidgetSummary.currentSchemaVersion)
        XCTAssertTrue(restored.servers.isEmpty)
        XCTAssertEqual(restored.healthyCount, 0)
        XCTAssertEqual(restored.unreachableCount, 0)
        XCTAssertNil(restored.lastHealthCheckAt)
    }

    func testUnknownSchemaVersionStillDecodes() throws {
        let json = #"{"schemaVersion":99,"generatedAt":"2023-11-14T22:13:20Z"}"#
        let restored = try XCTUnwrap(WidgetSharedStore.decode(Data(json.utf8)))
        XCTAssertEqual(restored.schemaVersion, 99)
    }

    func testCorruptedJSONReturnsNil() {
        XCTAssertNil(WidgetSharedStore.decode(Data("{ broken".utf8)))
    }

    func testPayloadContainsNoCredentialsOrHosts() throws {
        let server = Server(name: "Prod", host: "10.0.0.7", port: 22, username: "root",
                            lastConnected: now)
        let other = Server(name: "Backup", host: "10.0.0.9", port: 22, username: "root")
        let result = HealthCheckResult(
            id: server.id,
            serverName: "Prod",
            checkedAt: now,
            latencyMilliseconds: 12,
            metrics: [],
            ruleOutcomes: [],
            errorMessage: nil,
            pendingHostKey: nil
        )
        let summary = WidgetSummary.make(servers: [server, other],
                                         results: [server.id: result],
                                         now: now)
        let raw = String(decoding: try WidgetSharedStore.encode(summary), as: UTF8.self)

        for forbidden in ["password", "privateKey", "passphrase", "credential", "10.0.0.7", "10.0.0.9", "root"] {
            XCTAssertFalse(raw.localizedCaseInsensitiveContains(forbidden), "leaked \(forbidden): \(raw)")
        }
        XCTAssertEqual(summary.servers.count, 2)
        XCTAssertEqual(summary.healthyCount, 1)
        // 计数只覆盖实际执行过巡检的目标；未检查的服务器不误报为异常
        XCTAssertEqual(summary.unreachableCount, 0)
    }

    func testMakeSortsByLastConnectedAndCapsAtFive() throws {
        var servers: [Server] = []
        for index in 0..<7 {
            servers.append(Server(name: "S\(index)", host: "host\(index)", port: 22, username: "u",
                                  lastConnected: now.addingTimeInterval(Double(index))))
        }
        let summary = WidgetSummary.make(servers: servers, results: [:], now: now)
        XCTAssertEqual(summary.servers.count, 5)
        XCTAssertEqual(summary.servers.map(\.name), ["S6", "S5", "S4", "S3", "S2"])
        XCTAssertTrue(summary.servers.allSatisfy { $0.status == HealthCheckStatus.notChecked.rawValue })
        XCTAssertEqual(summary.unreachableCount, 0)
    }
}
