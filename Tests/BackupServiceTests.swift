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

    // MARK: - schemaVersion 2：跳板机与端口转发规则

    func testJumpHostAndPortForwardRulesSurviveRoundTrip() throws {
        let source = try ModelContainer(for: Server.self, QuickCommand.self, PortForwardRule.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(source)

        let jump = Server(name: "Bastion", host: "bastion.local", username: "ops")
        let target = Server(name: "App", host: "app.local", username: "deploy", jumpHostId: jump.id)
        let rule = PortForwardRule(serverId: target.id, name: "Postgres", direction: .local,
                                   bindHost: "127.0.0.1", bindPort: 15432,
                                   targetHost: "127.0.0.1", targetPort: 5432, autoStart: true)
        context.insert(jump); context.insert(target); context.insert(rule); try context.save()

        let data = try BackupService.export(servers: [jump, target], quickCommands: [], portForwardRules: [rule])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertNotNil(json["portForwardRules"])

        let destination = try ModelContainer(for: Server.self, QuickCommand.self, PortForwardRule.self,
                                             configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let summary = try BackupService.importBackup(from: data, modelContext: ModelContext(destination))
        XCTAssertEqual(summary.insertedServers, 2)
        XCTAssertEqual(summary.insertedRules, 1)

        let restoredRules = try ModelContext(destination).fetch(FetchDescriptor<PortForwardRule>())
        XCTAssertEqual(restoredRules.first?.id, rule.id)
        XCTAssertEqual(restoredRules.first?.bindPort, 15432)
        XCTAssertEqual(restoredRules.first?.autoStart, true)

        let restoredServers = try ModelContext(destination).fetch(FetchDescriptor<Server>())
        let restoredTarget = try XCTUnwrap(restoredServers.first { $0.id == target.id })
        XCTAssertEqual(restoredTarget.jumpHostId, jump.id)
    }

    func testLegacyVersion1BackupImportsWithoutNewFields() throws {
        let container = try ModelContainer(for: Server.self, QuickCommand.self, PortForwardRule.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        // v1 备份：没有 jumpHostId、没有 portForwardRules
        let json = """
        {"schemaVersion":1,"exportedAt":"2026-01-01T00:00:00Z",
         "servers":[{"id":"22222222-2222-2222-2222-222222222222","name":"Old","host":"old.local","port":22,
                     "username":"root","authMethod":"password","tags":[],"createdAt":"2026-01-01T00:00:00Z",
                     "notes":"","color":"#007AFF"}],
         "quickCommands":[],
         "settings":{"autoLockTimeout":300,"defaultPort":"22","sshConnectionTimeout":10,"sshCommandTimeout":30,
                     "terminalFontSize":14,"terminalFontName":"Menlo","colorScheme":"System",
                     "hapticFeedback":true,"language":"System"}}
        """
        let summary = try BackupService.importBackup(from: Data(json.utf8), modelContext: ModelContext(container))
        XCTAssertEqual(summary.insertedServers, 1)
        XCTAssertEqual(summary.insertedRules, 0)

        let servers = try ModelContext(container).fetch(FetchDescriptor<Server>())
        XCTAssertEqual(servers.first?.name, "Old")
        XCTAssertNil(servers.first?.jumpHostId)
    }

    func testPortForwardRuleWithUnknownServerIsSkipped() throws {
        let container = try ModelContainer(for: Server.self, QuickCommand.self, PortForwardRule.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let json = """
        {"schemaVersion":2,"exportedAt":"2026-01-01T00:00:00Z","servers":[],"quickCommands":[],
         "portForwardRules":[{"id":"33333333-3333-3333-3333-333333333333",
                              "serverId":"44444444-4444-4444-4444-444444444444","name":"Orphan",
                              "direction":"local","bindHost":"127.0.0.1","bindPort":8080,
                              "targetHost":"127.0.0.1","targetPort":80,"autoStart":false,
                              "createdAt":"2026-01-01T00:00:00Z"}],
         "settings":{"autoLockTimeout":300,"defaultPort":"22","sshConnectionTimeout":10,"sshCommandTimeout":30,
                     "terminalFontSize":14,"terminalFontName":"Menlo","colorScheme":"System",
                     "hapticFeedback":true,"language":"System"}}
        """
        let summary = try BackupService.importBackup(from: Data(json.utf8), modelContext: ModelContext(container))
        XCTAssertEqual(summary.insertedRules, 0)
        XCTAssertTrue(try ModelContext(container).fetch(FetchDescriptor<PortForwardRule>()).isEmpty)
    }
}
