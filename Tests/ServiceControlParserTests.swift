import XCTest
@testable import nexus_shell

final class ServiceControlParserTests: XCTestCase {
    func testParseSnapshotExtractsDockerAndSystemd() {
        let output = """
        @@NX_DOCKER
        a1b2c3d4e5f6\tredis\tredis:7-alpine\texited\tExited (0) 2 hours ago\t
        f6e5d4c3b2a1\tnginx\tnginx:1.25\trunning\tUp 3 days\t0.0.0.0:80->80/tcp
        @@NX_SYSTEMD
          nginx.service        loaded active   running A high performance web server
        ● broken.service       loaded failed   failed  Broken worker daemon
          cron.service         loaded inactive dead    Regular background program processing daemon
        """

        let snapshot = ServiceControlParser.parseSnapshot(output, capturedAt: Date())
        XCTAssertTrue(snapshot.dockerAvailable)
        XCTAssertTrue(snapshot.systemdAvailable)

        // Docker：running 优先排在前面
        XCTAssertEqual(snapshot.containers.count, 2)
        XCTAssertEqual(snapshot.containers[0].name, "nginx")
        XCTAssertTrue(snapshot.containers[0].isRunning)
        XCTAssertEqual(snapshot.containers[1].name, "redis")
        XCTAssertFalse(snapshot.containers[1].isRunning)

        // systemd：failed 优先，其次 active，最后 inactive；bullet "●" 被剥离
        XCTAssertEqual(snapshot.units.count, 3)
        XCTAssertEqual(snapshot.units[0].name, "broken.service")
        XCTAssertTrue(snapshot.units[0].isFailed)
        XCTAssertEqual(snapshot.units[1].name, "nginx.service")
        XCTAssertTrue(snapshot.units[1].isActive)
        XCTAssertEqual(snapshot.units[2].name, "cron.service")
    }

    func testParseSnapshotHandlesUnavailableTools() {
        let output = """
        @@NX_DOCKER
        @@NX_DOCKER_UNAVAILABLE
        @@NX_SYSTEMD
        @@NX_SYSTEMD_UNAVAILABLE
        """
        let snapshot = ServiceControlParser.parseSnapshot(output, capturedAt: Date())
        XCTAssertFalse(snapshot.dockerAvailable)
        XCTAssertFalse(snapshot.systemdAvailable)
        XCTAssertTrue(snapshot.containers.isEmpty)
        XCTAssertTrue(snapshot.units.isEmpty)
    }

    func testDockerCommandValidationBlocksInjection() {
        let bad = ["", "-f", "abc; rm -rf /", "nginx$(id)", "web app", "id`whoami`"]
        for value in bad {
            XCTAssertFalse(ServiceControlParser.isValidDockerID(value), "Expected rejection for \(value)")
            XCTAssertThrowsError(try ServiceControlParser.dockerActionCommand(id: value, action: .restart))
            XCTAssertThrowsError(try ServiceControlParser.dockerLogsCommand(id: value))
        }
        XCTAssertEqual(try ServiceControlParser.dockerActionCommand(id: "f6e5d4c3b2a1", action: .start), "docker start f6e5d4c3b2a1")
        XCTAssertEqual(try ServiceControlParser.dockerLogsCommand(id: "my_app-1.0", tail: 5), "docker logs --tail 20 my_app-1.0 2>&1")
        XCTAssertEqual(try ServiceControlParser.dockerLogsCommand(id: "my_app-1.0", tail: 9999), "docker logs --tail 500 my_app-1.0 2>&1")
    }

    func testSystemdCommandValidationBlocksInjection() {
        let bad = ["", "--all", "nginx.service; reboot", "foo$(bar)", "my service"]
        for value in bad {
            XCTAssertFalse(ServiceControlParser.isValidSystemdUnit(value), "Expected rejection for \(value)")
            XCTAssertThrowsError(try ServiceControlParser.systemdActionCommand(unit: value, action: .stop))
            XCTAssertThrowsError(try ServiceControlParser.systemdLogsCommand(unit: value))
        }
        XCTAssertEqual(try ServiceControlParser.systemdActionCommand(unit: "user@1000.service", action: .restart), "systemctl restart user@1000.service")
        XCTAssertEqual(try ServiceControlParser.systemdLogsCommand(unit: "nginx.service", tail: 100), "journalctl -u nginx.service -n 100 --no-pager 2>&1")
    }
}
