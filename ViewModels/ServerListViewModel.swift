import Foundation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class ServerListViewModel {
    var servers: [Server] = []
    var groups: [ServerGroup] = []
    var searchText: String = ""
    var selectedGroup: ServerGroup?
    var isLoading: Bool = false
    var errorMessage: String?

    private var modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var filteredServers: [Server] {
        var result = servers

        if let selectedGroup {
            result = result.filter { $0.groupId == selectedGroup.id }
        }

        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter {
                $0.name.lowercased().contains(query) ||
                $0.host.lowercased().contains(query) ||
                $0.username.lowercased().contains(query) ||
                $0.tags.contains { $0.lowercased().contains(query) }
            }
        }

        return result
    }

    func loadServers() {
        isLoading = true
        defer { isLoading = false }

        let descriptor = FetchDescriptor<Server>(sortBy: [SortDescriptor(\.lastConnected, order: .reverse)])
        do {
            servers = try modelContext.fetch(descriptor)
        } catch {
            AppLogger.database.error("Failed to fetch servers: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to load servers")
        }

        let groupDescriptor = FetchDescriptor<ServerGroup>(sortBy: [SortDescriptor(\.sortOrder)])
        do {
            groups = try modelContext.fetch(groupDescriptor)
        } catch {
            AppLogger.database.error("Failed to fetch groups: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to load groups")
        }

        // P0-3：先取局部快照，让 insert 的对象与赋给 groups 的是同一批（UUID 不再错位）
        if groups.isEmpty && !UserDefaults.standard.bool(forKey: AppDefaults.Keys.hasSeededDefaultGroups) {
            let defaults = ServerGroup.defaultGroups
            for (index, group) in defaults.enumerated() {
                group.sortOrder = index
                modelContext.insert(group)
            }
            do {
                try modelContext.save()
                groups = defaults
                UserDefaults.standard.set(true, forKey: AppDefaults.Keys.hasSeededDefaultGroups)
            } catch {
                AppLogger.database.error("Failed to seed default groups: \(error.localizedDescription)")
                errorMessage = String(localized: "Failed to save groups")
            }
        }
    }

    func addServer(_ server: Server) {
        modelContext.insert(server)
        servers.append(server)
        save()
    }

    /// 编辑已就地在托管对象上完成，这里只需持久化（servers 数组持有的是同一实例）。
    func updateServer(_ server: Server) {
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        }
        save()
    }

    func deleteServer(_ server: Server) {
        let serverId = server.id

        // 闭环⓪：被其他服务器引用为跳板机时拦截删除，提示先解除引用（避免断链）。
        let dependents = JumpHostResolver.dependents(of: serverId, nodes: servers.map(\.jumpNode))
        if !dependents.isEmpty {
            let names = dependents.map { $0.name.isEmpty ? $0.id.uuidString : $0.name }.joined(separator: ", ")
            errorMessage = String(
                localized: "This server is used as a jump host by \(names). Remove those references first.",
                comment: "Jump host reference delete guard"
            )
            return
        }

        // 闭环①：广播通知，断开该服务器可能存在的活跃 SSH 会话（TerminalView 监听处理）。
        NotificationCenter.default.post(
            name: .nexusShellDidDeleteServer,
            object: serverId
        )

        // 闭环②：清理 Keychain 凭据（密码 / 私钥 / Passphrase）。
        do {
            try KeychainService.shared.deleteCredentials(for: serverId)
        } catch {
            AppLogger.keychain.error("Failed to delete credentials for \(serverId.uuidString): \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to delete stored credentials")
        }

        // 闭环③：清理该服务器名下所有孤儿命令历史。
        let historyDescriptor = FetchDescriptor<CommandHistory>(
            predicate: #Predicate { $0.serverId == serverId }
        )
        do {
            let histories = try modelContext.fetch(historyDescriptor)
            for history in histories {
                modelContext.delete(history)
            }
        } catch {
            AppLogger.database.error("Failed to fetch command history for \(serverId.uuidString): \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to delete command history")
        }

        // 闭环③b：级联关闭并清理该服务器的端口转发规则，避免遗留监听端口。
        let forwardDescriptor = FetchDescriptor<PortForwardRule>(predicate: #Predicate { $0.serverId == serverId })
        if let forwardRules = try? modelContext.fetch(forwardDescriptor) {
            let snapshots = forwardRules.map(\.snapshot)
            if !snapshots.isEmpty {
                Task { @MainActor in
                    await PortForwardService.shared.stopAll(for: serverId, rules: snapshots)
                }
            }
            for rule in forwardRules { modelContext.delete(rule) }
        }

        // 闭环④：删除 Server 实体本身并持久化。
        modelContext.delete(server)
        servers.removeAll { $0.id == serverId }
        save()
    }

    func deleteServers(at offsets: IndexSet) {
        let serversToDelete = offsets.map { filteredServers[$0] }
        for server in serversToDelete {
            deleteServer(server)
        }
    }

    func moveServer(from source: IndexSet, to destination: Int) {
        var sorted = filteredServers
        sorted.move(fromOffsets: source, toOffset: destination)
        servers = sorted
        save()
    }

    func addGroup(_ group: ServerGroup) {
        modelContext.insert(group)
        groups.append(group)
        save()
    }

    /// 就地更新分组（名称/图标/颜色），保持 id 与 sortOrder 不变。
    func updateGroup(_ group: ServerGroup, name: String, icon: String, color: String) {
        group.name = name
        group.icon = icon
        group.color = color
        save()
    }

    func deleteGroup(_ group: ServerGroup) {
        modelContext.delete(group)
        groups.removeAll { $0.id == group.id }
        for server in servers where server.groupId == group.id {
            server.groupId = nil
        }
        save()
    }

    func serverCount(for group: ServerGroup) -> Int {
        servers.filter { $0.groupId == group.id }.count
    }

    func updateLastConnected(for server: Server) {
        server.lastConnected = Date()
        save()
    }

    private func save() {
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to save model context: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }
}
