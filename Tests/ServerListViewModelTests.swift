import XCTest
import SwiftData
@testable import nexus_shell

/// 服务器列表 ViewModel 测试：覆盖分组种子 UUID 稳定、筛选、分组就地更新。
@MainActor
final class ServerListViewModelTests: XCTestCase {

    var container: ModelContainer!
    var context: ModelContext!

    override func setUp() async throws {
        let schema = Schema([Server.self, ServerGroup.self, CommandHistory.self, QuickCommand.self, KnownHost.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: config)
        context = ModelContext(container)
        UserDefaults.standard.removeObject(forKey: AppDefaults.Keys.hasSeededDefaultGroups)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AppDefaults.Keys.hasSeededDefaultGroups)
        container = nil
        context = nil
    }

    func testDefaultGroupsSeededOnceWithStableIDs() throws {
        let vm = ServerListViewModel(modelContext: context)
        vm.loadServers()
        XCTAssertEqual(vm.groups.count, 4)
        let ids = vm.groups.map { $0.id }
        let orders = vm.groups.map { $0.sortOrder }
        XCTAssertEqual(Set(ids).count, 4, "默认分组 UUID 应唯一")
        XCTAssertEqual(orders, [0, 1, 2, 3], "sortOrder 应连续")

        // 再次加载不应重复种子
        let vm2 = ServerListViewModel(modelContext: context)
        vm2.loadServers()
        XCTAssertEqual(vm2.groups.count, 4)
    }

    func testFilterByGroupAndSearch() throws {
        let g1 = ServerGroup(name: "Prod", icon: "server", color: "#007AFF", sortOrder: 0)
        context.insert(g1)
        let s1 = Server(name: "Alpha", host: "alpha.example.com", username: "root", groupId: g1.id)
        let s2 = Server(name: "Beta", host: "beta.example.com", username: "deploy")
        context.insert(s1)
        context.insert(s2)
        try context.save()

        let vm = ServerListViewModel(modelContext: context)
        vm.loadServers()
        XCTAssertEqual(vm.servers.count, 2)

        vm.selectedGroup = g1
        XCTAssertEqual(vm.filteredServers.count, 1)
        XCTAssertEqual(vm.filteredServers.first?.name, "Alpha")

        vm.selectedGroup = nil
        vm.searchText = "beta"
        XCTAssertEqual(vm.filteredServers.count, 1)
        XCTAssertEqual(vm.filteredServers.first?.name, "Beta")
    }

    func testUpdateGroupInPlace() throws {
        let group = ServerGroup(name: "Old", icon: "folder", color: "#000000", sortOrder: 0)
        context.insert(group)
        try context.save()
        let vm = ServerListViewModel(modelContext: context)
        vm.updateGroup(group, name: "New", icon: "star", color: "#FFFFFF")
        XCTAssertEqual(group.name, "New")
        XCTAssertEqual(group.icon, "star")
        XCTAssertEqual(group.color, "#FFFFFF")
    }
}
