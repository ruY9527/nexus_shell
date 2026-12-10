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

    // MARK: - 分屏（3.1）

    func testOpenSplitCreatesSecondaryPaneWithoutLosingPrimary() {
        let manager = TerminalSessionManager()
        let first = makeServer(name: "First", host: "first.local")
        let second = makeServer(name: "Second", host: "second.local")
        let primary = manager.createNewSession(for: first)

        let secondarySession = manager.openSplit(for: second)

        XCTAssertEqual(manager.currentSessionID, primary.sessionID)
        XCTAssertEqual(manager.secondarySessionID, secondarySession.sessionID)
        XCTAssertTrue(manager.isSplitEnabled)
        XCTAssertEqual(manager.focusedPane, .secondary)
        XCTAssertTrue(manager.secondarySession === secondarySession)
        XCTAssertTrue(manager.focusedSession === secondarySession)
        XCTAssertEqual(manager.orderedIDs, [primary.sessionID, secondarySession.sessionID])
    }

    func testOpenSplitWithoutExistingSessionsStaysSinglePane() {
        let manager = TerminalSessionManager()
        let server = makeServer(name: "Solo", host: "solo.local")

        let session = manager.openSplit(for: server)

        XCTAssertEqual(manager.currentSessionID, session.sessionID)
        XCTAssertNil(manager.secondarySessionID)
        XCTAssertFalse(manager.isSplitEnabled)
        XCTAssertEqual(manager.focusedPane, .primary)
    }

    func testOpenSplitRejectsSessionAlreadyInPrimaryPane() {
        let manager = TerminalSessionManager()
        let session = manager.createNewSession(for: makeServer(name: "Only", host: "only.local"))

        manager.openSplit(with: session.sessionID)

        XCTAssertNil(manager.secondarySessionID)
        XCTAssertFalse(manager.isSplitEnabled)
    }

    func testToggleFocusAlternatesOnlyWhenSplit() {
        let manager = TerminalSessionManager()
        let primary = manager.createNewSession(for: makeServer(name: "A", host: "a.local"))
        _ = manager.createNewSession(for: makeServer(name: "B", host: "b.local"))
        manager.openSplit(with: primary.sessionID)

        XCTAssertEqual(manager.focusedPane, .secondary)
        XCTAssertTrue(manager.focusedSession === primary)
        manager.toggleFocus()
        XCTAssertEqual(manager.focusedPane, .primary)
        XCTAssertTrue(manager.focusedSession === manager.currentSession)
        manager.toggleFocus()
        XCTAssertTrue(manager.focusedSession === primary)

        manager.closeSplit()
        XCTAssertNil(manager.secondarySessionID)
        XCTAssertEqual(manager.focusedPane, .primary)
        manager.toggleFocus()
        XCTAssertEqual(manager.focusedPane, .primary, "未分屏时切换焦点应为无操作")
    }

    func testClosingSecondarySessionFallsBackToSinglePane() {
        let manager = TerminalSessionManager()
        let primary = manager.createNewSession(for: makeServer(name: "A", host: "a.local"))
        let secondary = manager.createNewSession(for: makeServer(name: "B", host: "b.local"))
        manager.openSplit(with: primary.sessionID)
        XCTAssertEqual(manager.secondarySessionID, primary.sessionID)

        manager.closeSession(id: primary.sessionID)

        XCTAssertNil(manager.secondarySessionID)
        XCTAssertFalse(manager.isSplitEnabled)
        XCTAssertEqual(manager.focusedPane, .primary)
        XCTAssertEqual(manager.currentSessionID, secondary.sessionID)
        XCTAssertNotNil(manager.sessions[secondary.sessionID], "主窗格会话不应受影响")
    }

    func testSelectRoutesToFocusedSecondaryPane() {
        let manager = TerminalSessionManager()
        let primary = manager.createNewSession(for: makeServer(name: "A", host: "a.local"))
        let secondary = manager.createNewSession(for: makeServer(name: "B", host: "b.local"))
        let third = manager.createNewSession(for: makeServer(name: "C", host: "c.local"))
        manager.select(id: primary.sessionID)
        manager.openSplit(with: secondary.sessionID)
        XCTAssertEqual(manager.focusedPane, .secondary)

        // 焦点在副窗格：选择其它会话应替换副窗格，主窗格保持不变
        manager.select(id: third.sessionID)
        XCTAssertEqual(manager.secondarySessionID, third.sessionID)
        XCTAssertEqual(manager.currentSessionID, primary.sessionID)

        // 再次选择副窗格当前会话：只保持焦点，不改变绑定
        manager.select(id: third.sessionID)
        XCTAssertEqual(manager.focusedPane, .secondary)
        XCTAssertEqual(manager.secondarySessionID, third.sessionID)
        XCTAssertEqual(manager.currentSessionID, primary.sessionID)

        // 选择主窗格当前会话：焦点回到主窗格
        manager.select(id: primary.sessionID)
        XCTAssertEqual(manager.focusedPane, .primary)
        XCTAssertEqual(manager.currentSessionID, primary.sessionID)
        XCTAssertEqual(manager.secondarySessionID, third.sessionID)
    }

    func testClosingAllSessionsClearsSplitState() {
        let manager = TerminalSessionManager()
        let primary = manager.createNewSession(for: makeServer(name: "A", host: "a.local"))
        let secondary = manager.createNewSession(for: makeServer(name: "B", host: "b.local"))
        manager.openSplit(with: primary.sessionID)

        manager.closeSession(id: primary.sessionID)
        manager.closeSession(id: secondary.sessionID)

        XCTAssertTrue(manager.sessions.isEmpty)
        XCTAssertNil(manager.currentSessionID)
        XCTAssertNil(manager.secondarySessionID)
        XCTAssertEqual(manager.focusedPane, .primary)
    }

    func testDeletingServerClearsSplitWhenSecondaryRemoved() {
        let manager = TerminalSessionManager()
        let kept = makeServer(name: "Kept", host: "kept.local")
        let removed = makeServer(name: "Removed", host: "removed.local")
        let keptSession = manager.createNewSession(for: kept)
        let secondary = manager.createNewSession(for: removed)
        manager.select(id: keptSession.sessionID)
        manager.openSplit(with: secondary.sessionID)

        manager.handleServerDeleted(id: removed.id)

        XCTAssertNil(manager.secondarySessionID)
        XCTAssertFalse(manager.isSplitEnabled)
        XCTAssertEqual(manager.focusedPane, .primary)
        XCTAssertEqual(manager.sessions.count, 1)
    }
}
