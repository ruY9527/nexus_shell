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

        XCTAssertEqual(manager.currentSessionID, secondSession.sessionID)
        XCTAssertTrue(manager.currentSession === secondSession)
        XCTAssertFalse(manager.currentSession === firstSession)
        XCTAssertEqual(manager.orderedIDs, [firstSession.sessionID, secondSession.sessionID])
        XCTAssertEqual(manager.sessions.count, 2)
        XCTAssertNotEqual(firstSession.sessionID, first.id)
        XCTAssertNotEqual(secondSession.sessionID, second.id)
    }

    func testReopeningExistingServerSwitchesWithoutCreatingDuplicate() {
        let manager = TerminalSessionManager()
        let first = makeServer(name: "First", host: "first.local")
        let second = makeServer(name: "Second", host: "second.local")

        let firstSession = manager.session(for: first)
        let secondSession = manager.session(for: second)
        let reopened = manager.session(for: first)

        XCTAssertTrue(reopened === firstSession)
        XCTAssertTrue(manager.currentSession === firstSession)
        XCTAssertEqual(manager.currentSessionID, firstSession.sessionID)
        XCTAssertEqual(manager.orderedIDs, [firstSession.sessionID, secondSession.sessionID])
        XCTAssertEqual(manager.sessions.count, 2)
    }

    func testCreateNewSessionAllowsSameServerDuplicatesAndFocusesLatest() {
        let manager = TerminalSessionManager()
        let server = makeServer(name: "Same", host: "same.local")

        let first = manager.createNewSession(for: server)
        let second = manager.createNewSession(for: server)

        XCTAssertNotEqual(first.sessionID, second.sessionID)
        XCTAssertEqual(manager.sessions.count, 2)
        XCTAssertEqual(manager.currentSessionID, second.sessionID)
        XCTAssertEqual(manager.orderedSessions.map(\.sessionID), [first.sessionID, second.sessionID])
        XCTAssertTrue(manager.session(for: server) === second)
        XCTAssertEqual(manager.sessions.count, 2)
    }

    func testClosingCurrentSessionSelectsNeighborWithoutAffectingSameServerSibling() {
        let manager = TerminalSessionManager()
        let server = makeServer(name: "Same", host: "same.local")
        let first = manager.createNewSession(for: server)
        let second = manager.createNewSession(for: server)

        manager.closeSession(id: second.sessionID)

        XCTAssertEqual(manager.currentSessionID, first.sessionID)
        XCTAssertEqual(manager.orderedIDs, [first.sessionID])
        XCTAssertNotNil(manager.sessions[first.sessionID])
    }

    func testDeletingServerClosesAllOfItsSessionsOnly() {
        let manager = TerminalSessionManager()
        let removed = makeServer(name: "Removed", host: "removed.local")
        let retained = makeServer(name: "Retained", host: "retained.local")
        _ = manager.createNewSession(for: removed)
        let retainedSession = manager.createNewSession(for: retained)
        _ = manager.createNewSession(for: removed)

        manager.handleServerDeleted(id: removed.id)

        XCTAssertEqual(manager.sessions.count, 1)
        XCTAssertEqual(manager.orderedIDs, [retainedSession.sessionID])
        XCTAssertEqual(manager.currentSessionID, retainedSession.sessionID)
    }
}
