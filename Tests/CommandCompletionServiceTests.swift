import XCTest
@testable import nexus_shell

final class CommandCompletionServiceTests: XCTestCase {
    private let service = CommandCompletionService()

    func testHistoryPrecedesQuickAndCommonCommandsAndDuplicatesAreRemoved() {
        let quick = QuickCommand(name: "List block devices", command: "lsblk", category: "System")

        let result = service.suggestions(
            for: "ls",
            history: ["ls -la", "ls /var"],
            quickCommands: [quick]
        )

        XCTAssertEqual(Array(result.prefix(3)), ["ls -la", "ls /var", "lsblk"])
        XCTAssertEqual(result.filter { $0 == "ls -la" }.count, 1)
        XCTAssertLessThanOrEqual(result.count, 6)
    }

    func testQuickCommandNameMatchesButSuggestionUsesCommand() {
        let quick = QuickCommand(name: "Docker containers", command: "container ls --all", category: "Docker")

        let result = service.suggestions(for: "doc", history: [], quickCommands: [quick])

        XCTAssertEqual(result.first, "container ls --all")
        XCTAssertTrue(result.contains("docker ps"))
    }

    func testMatchingIsCaseInsensitiveAndLimitIsApplied() {
        let result = service.suggestions(
            for: "LS",
            history: ["ls -la", "LS -LA", "ls /tmp"],
            quickCommands: [],
            limit: 2
        )

        XCTAssertEqual(result, ["ls -la", "ls /tmp"])
    }

    func testBlankInputReturnsNoSuggestions() {
        XCTAssertTrue(service.suggestions(for: "   ", history: ["ls"], quickCommands: []).isEmpty)
    }
}
