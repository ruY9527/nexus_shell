import XCTest
@testable import nexus_shell

/// 端口转发规则校验、命令预览与运行状态文案测试。
final class PortForwardRuleTests: XCTestCase {

    private func makeRule(
        name: String = "Web",
        direction: PortForwardDirection = .local,
        bindHost: String = "127.0.0.1",
        bindPort: Int = 8080,
        targetHost: String = "127.0.0.1",
        targetPort: Int = 80
    ) -> PortForwardRule {
        PortForwardRule(serverId: UUID(), name: name, direction: direction,
                        bindHost: bindHost, bindPort: bindPort,
                        targetHost: targetHost, targetPort: targetPort)
    }

    func testValidLocalRule() {
        let rule = makeRule()
        XCTAssertNil(rule.validationError())
    }

    func testNameIsRequired() {
        XCTAssertNotNil(makeRule(name: "  ").validationError())
    }

    func testPortRangeIsValidated() {
        XCTAssertNotNil(makeRule(bindPort: 0).validationError())
        XCTAssertNotNil(makeRule(bindPort: 70000).validationError())
        XCTAssertNotNil(makeRule(targetPort: 0).validationError())
    }

    func testRemoteRuleRequiresBindHost() {
        XCTAssertNotNil(makeRule(direction: .remote, bindHost: "").validationError())
        // 本地转发的监听地址固定回环，不做必填校验
        XCTAssertNil(makeRule(direction: .local, bindHost: "").validationError())
    }

    func testTargetHostIsRequired() {
        XCTAssertNotNil(makeRule(targetHost: "").validationError())
    }

    func testCommandPreviewMatchesSSHFlags() {
        XCTAssertEqual(makeRule(direction: .local, bindPort: 5432, targetHost: "db.internal", targetPort: 5432)
            .commandPreview, "ssh -L 5432:db.internal:5432 user@host")
        XCTAssertEqual(makeRule(direction: .remote, bindHost: "0.0.0.0", bindPort: 9000,
                                targetHost: "127.0.0.1", targetPort: 3000)
            .commandPreview, "ssh -R 0.0.0.0:9000:127.0.0.1:3000 user@host")
    }

    func testDirectionDisplayAndPrefix() {
        XCTAssertEqual(PortForwardDirection.local.summaryPrefix, "-L")
        XCTAssertEqual(PortForwardDirection.remote.summaryPrefix, "-R")
        XCTAssertFalse(PortForwardDirection.local.displayName.isEmpty)
        XCTAssertFalse(PortForwardDirection.remote.displayName.isEmpty)
    }

    func testSnapshotReflectsRule() {
        let rule = makeRule(name: "Cache", direction: .remote, bindHost: "0.0.0.0",
                            bindPort: 6379, targetHost: "10.0.0.5", targetPort: 6379)
        let snapshot = rule.snapshot
        XCTAssertEqual(snapshot.id, rule.id)
        XCTAssertEqual(snapshot.serverId, rule.serverId)
        XCTAssertEqual(snapshot.name, "Cache")
        XCTAssertEqual(snapshot.direction, .remote)
        XCTAssertEqual(snapshot.bindPort, 6379)
        XCTAssertEqual(snapshot.targetPort, 6379)
        XCTAssertEqual(snapshot.targetHost, "10.0.0.5")
    }

    func testStatusFlags() {
        XCTAssertFalse(PortForwardStatus.stopped.isRunning)
        XCTAssertFalse(PortForwardStatus.stopped.isBusy)
        XCTAssertTrue(PortForwardStatus.starting.isBusy)
        XCTAssertFalse(PortForwardStatus.starting.isRunning)
        XCTAssertTrue(PortForwardStatus.running(connections: 2).isRunning)
        XCTAssertTrue(PortForwardStatus.running(connections: 0).isBusy)
        XCTAssertFalse(PortForwardStatus.failed("boom").isBusy)
        XCTAssertEqual(PortForwardStatus.failed("boom").displayText, "boom")
    }
}
