import Foundation

// MARK: - 分组编辑器

enum ServerSheetMode: Identifiable {
    case add
    case edit(Server)

    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let server): return "edit-\(server.id.uuidString)"
        }
    }
    var server: Server? {
        switch self {
        case .add: return nil
        case .edit(let server): return server
        }
    }
}

enum GroupSheetMode: Identifiable {
    case add
    case edit(ServerGroup)

    var id: String {
        switch self {
        case .add: return "group-add"
        case .edit(let group): return "group-edit-\(group.id.uuidString)"
        }
    }
}
