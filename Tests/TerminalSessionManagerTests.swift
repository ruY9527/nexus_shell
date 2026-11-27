import XCTest
@testable import nexus_shell

@MainActor
final class TerminalSessionManagerTests: XCTestCase {
    private func makeServer(name: String, host: String) -> Server {
        Server(name: name, host: host, username: "tester")
    }

    func testOpeningSecondServerSelectsItsSession() {
        let manager = TerminalSessionManager()
        let first = makeServer(name: "First", host: "first.local")
        let second = makeServer(name: "Second", host: "second.local")

        let firstSession = manager.session(for: first)
        let secondSession = manager.session(for: second)

        XCTAssertEqual(manager.currentSessionID, second.id)
        XCTAssertTrue(manager.current === secondSession)
        XCTAssertFalse(manager.current === firstSession)
        XCTAssertEqual(manager.orderedSessionIDs, [first.id, second.id])
        XCTAssertEqual(manager.sessions.count, 2)
    }

    func testReopeningExistingServerSwitchesWithoutCreatingDuplicate() {
        let manager = TerminalSessionManager()
        let first = makeServer(name: "First", host: "first.local")
        let second = makeServer(name: "Second", host: "second.local")

        let firstSession = manager.session(for: first)
        _ = manager.session(for: second)
        let reopened = manager.session(for: first)

        XCTAssertTrue(reopened === firstSession)
        XCTAssertTrue(manager.current === firstSession)
        XCTAssertEqual(manager.currentSessionID, first.id)
        XCTAssertEqual(manager.orderedSessionIDs, [first.id, second.id])
        XCTAssertEqual(manager.sessions.count, 2)
    }
}
