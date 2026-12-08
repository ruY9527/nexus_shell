import XCTest
import SwiftData
@testable import nexus_shell

/// 服务器编辑 ViewModel 测试：覆盖就地更新保留身份字段、端口校验、默认端口。
@MainActor
final class ServerEditViewModelTests: XCTestCase {

    var container: ModelContainer!
    var context: ModelContext!

    override func setUp() async throws {
        let schema = Schema([Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: config)
        context = ModelContext(container)
    }

    override func tearDown() async throws {
        container = nil
        context = nil
    }

    func testNewServerUsesDefaultPort() {
        UserDefaults.standard.set("2222", forKey: AppDefaults.Keys.defaultPort)
        defer { UserDefaults.standard.removeObject(forKey: AppDefaults.Keys.defaultPort) }
        let vm = ServerEditViewModel(modelContext: context)
        XCTAssertEqual(vm.port, "2222")
    }

    func testValidation() {
        let vm = ServerEditViewModel(modelContext: context)
        XCTAssertFalse(vm.isValid)
        vm.name = "Prod"
        vm.host = "example.com"
        vm.username = "root"
        XCTAssertTrue(vm.isValid)
    }

    func testInvalidPortRejected() {
        let vm = ServerEditViewModel(modelContext: context)
        vm.name = "Prod"
        vm.host = "example.com"
        vm.username = "root"
        vm.port = "99999"
        XCTAssertFalse(vm.isValid)
    }

    func testApplyChangesPreservesIdentity() throws {
        let server = Server()
        server.name = "Old"
        server.host = "old.example.com"
        server.username = "admin"
        server.port = 22
        let originalID = server.id
        let originalCreated = server.createdAt
        server.lastConnected = Date()
        let originalLastConnected = server.lastConnected
        context.insert(server)
        try context.save()

        let vm = ServerEditViewModel(server: server, modelContext: context)
        vm.name = "New"
        vm.host = "new.example.com"
        let saved = try vm.applyChanges()

        XCTAssertEqual(saved.id, originalID)
        XCTAssertEqual(saved.createdAt, originalCreated)
        XCTAssertEqual(saved.lastConnected, originalLastConnected)
        XCTAssertEqual(saved.name, "New")
        XCTAssertEqual(saved.host, "new.example.com")
    }
}
