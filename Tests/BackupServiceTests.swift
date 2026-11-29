import XCTest
import SwiftData
@testable import nexus_shell

@MainActor
final class BackupServiceTests: XCTestCase {
    func testBackupRoundTripPreservesRecordsAndExcludesSecrets() throws {
        let container = try ModelContainer(for: Server.self, QuickCommand.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let server = Server(name: "Build", host: "build.local", username: "ci", tags: ["linux"], notes: "agent")
        let command = QuickCommand(name: "Version", command: "uname -a", sortOrder: 2, isGlobal: false)
        context.insert(server); context.insert(command); try context.save()

        let data = try BackupService.export(servers: [server], quickCommands: [command])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("schemaVersion"))
        XCTAssertFalse(text.contains("privateKey"))
        XCTAssertFalse(text.contains("passphrase"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let exportedServers = try XCTUnwrap(json["servers"] as? [[String: Any]])
        XCTAssertNil(exportedServers.first?["password"])

        let target = try ModelContainer(for: Server.self, QuickCommand.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let summary = try BackupService.importBackup(from: data, modelContext: ModelContext(target))
        XCTAssertEqual(summary.insertedServers, 1)
        XCTAssertEqual(summary.insertedCommands, 1)
        let restored = try ModelContext(target).fetch(FetchDescriptor<Server>())
        let restoredCommands = try ModelContext(target).fetch(FetchDescriptor<QuickCommand>())
        XCTAssertEqual(restored.first?.id, server.id)
        XCTAssertEqual(restored.first?.tags, ["linux"])
        XCTAssertEqual(restoredCommands.first?.isGlobal, false)
    }

    func testUnsupportedVersionIsRejected() throws {
        let container = try ModelContainer(for: Server.self, QuickCommand.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let json = #"{"schemaVersion":999,"exportedAt":"2026-01-01T00:00:00Z","servers":[],"quickCommands":[],"settings":{"autoLockTimeout":300,"defaultPort":"22","sshConnectionTimeout":10,"sshCommandTimeout":30,"terminalFontSize":14,"terminalFontName":"Menlo","colorScheme":"System","hapticFeedback":true,"language":"System"}}"#
        XCTAssertThrowsError(try BackupService.importBackup(from: Data(json.utf8), modelContext: ModelContext(container))) { error in
            XCTAssertEqual(error as? BackupError, .unsupportedVersion(999))
        }
    }
}
