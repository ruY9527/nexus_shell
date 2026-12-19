import XCTest
@testable import nexus_shell

final class SSHConfigServiceTests: XCTestCase {
    func testParseHandlesCommentsWildcardsMatchAndIdentityFlag() {
        let config = """
        # Global defaults
        Host *
            ServerAliveInterval 60

        Host bastion
            HostName 203.0.113.10
            User ops
            Port 2222
            IdentityFile ~/.ssh/id_ed25519

        Host prod-web prod-api
            HostName 10.0.1.25
            User deploy
            ProxyJump bastion
            Port 99999

        Match host *.internal
            User internal-user

        Host quoted-box
            HostName="10.0.2.5"
            User "admin"
            ProxyJump none
        """

        let entries = SSHConfigService.parse(config)
        XCTAssertEqual(entries.count, 4)

        XCTAssertEqual(entries[0].alias, "bastion")
        XCTAssertEqual(entries[0].hostName, "203.0.113.10")
        XCTAssertEqual(entries[0].user, "ops")
        XCTAssertEqual(entries[0].port, 2222)
        XCTAssertTrue(entries[0].hasIdentityFile)
        XCTAssertNil(entries[0].proxyJump)

        XCTAssertEqual(entries[1].alias, "prod-web")
        XCTAssertEqual(entries[1].proxyJump, "bastion")
        // 非法端口 99999 回退默认 22
        XCTAssertEqual(entries[1].port, 22)
        XCTAssertFalse(entries[1].hasIdentityFile)

        XCTAssertEqual(entries[2].alias, "prod-api")
        XCTAssertEqual(entries[2].hostName, "10.0.1.25")

        XCTAssertEqual(entries[3].alias, "quoted-box")
        XCTAssertEqual(entries[3].hostName, "10.0.2.5")
        XCTAssertEqual(entries[3].user, "admin")
        XCTAssertNil(entries[3].proxyJump)
    }

    func testExportProducesSanitizedConfigWithProxyJump() {
        let bastion = Server(name: "Jump Bastion", host: "203.0.113.10", port: 2222, username: "ops")
        let app = Server(name: "App Server", host: "10.0.1.50", port: 22, username: "deploy", jumpHostId: bastion.id)

        let exported = SSHConfigService.export(servers: [bastion, app])
        XCTAssertTrue(exported.contains("Host Jump-Bastion"))
        XCTAssertTrue(exported.contains("Port 2222"))
        XCTAssertTrue(exported.contains("Host App-Server"))
        XCTAssertTrue(exported.contains("ProxyJump Jump-Bastion"))
        // 默认端口 22 不输出冗余 Port 行
        XCTAssertFalse(exported.contains("Port 22\n"))
        // 绝不输出凭据或私钥字段
        XCTAssertFalse(exported.contains("IdentityFile"))
        XCTAssertFalse(exported.contains("Password"))
    }
}
