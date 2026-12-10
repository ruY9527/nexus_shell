import Foundation

/// 跳板机链路解析与环路检测。
///
/// 纯值类型输入（`JumpHostNode`）保证可单元测试，不依赖 SwiftData 容器。
enum JumpHostResolver {
    struct JumpHostNode: Sendable, Equatable, Identifiable {
        let id: UUID
        let name: String
        let jumpHostId: UUID?
    }

    enum ValidationError: LocalizedError, Equatable {
        case selfReference
        case cycle(names: [String])
        case missingJumpHost(name: String)
        case tooDeep

        var errorDescription: String? {
            switch self {
            case .selfReference:
                return String(localized: "A server cannot use itself as a jump host", comment: "Jump host self reference error")
            case .cycle(let names):
                return String(localized: "Jump host loop detected: \(names.joined(separator: " → "))", comment: "Jump host cycle error")
            case .missingJumpHost(let name):
                return String(localized: "Jump host no longer exists: \(name)", comment: "Missing jump host error")
            case .tooDeep:
                return String(localized: "Jump host chain is too deep (maximum 3 hops)", comment: "Jump host depth error")
            }
        }
    }

    /// 允许的最大跳数，避免异常数据造成过长的握手链路。
    static let maximumHops = 3

    /// 校验把 `candidateJumpID` 设为 `serverID` 的跳板机是否合法。
    static func validateAssignment(
        serverID: UUID,
        candidateJumpID: UUID?,
        nodes: [JumpHostNode]
    ) throws {
        guard let candidateJumpID else { return }
        guard candidateJumpID != serverID else { throw ValidationError.selfReference }
        guard nodes.contains(where: { $0.id == candidateJumpID }) else {
            throw ValidationError.missingJumpHost(name: candidateJumpID.uuidString)
        }
        // 模拟赋值后再做一次链路解析，能发现 A → B → A 这类回环
        var updated = nodes
        if let index = updated.firstIndex(where: { $0.id == serverID }) {
            updated[index] = JumpHostNode(id: serverID, name: updated[index].name, jumpHostId: candidateJumpID)
        }
        _ = try chain(for: serverID, nodes: updated)
    }

    /// 返回从最外层跳板机到目标的连接顺序（不含目标服务器自身）。
    /// 例如 A 的跳板机是 B、B 的跳板机是 C，则返回 `[C, B]`。
    static func chain(for serverID: UUID, nodes: [JumpHostNode]) throws -> [UUID] {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let root = byID[serverID] else { throw ValidationError.missingJumpHost(name: serverID.uuidString) }

        var hops: [UUID] = []
        var visited: Set<UUID> = [serverID]
        var current = root

        while let nextID = current.jumpHostId {
            guard let next = byID[nextID] else {
                throw ValidationError.missingJumpHost(name: current.name.isEmpty ? nextID.uuidString : current.name)
            }
            guard !visited.contains(nextID) else {
                let names = hops.reversed().map { byID[$0]?.name ?? $0.uuidString } + [next.name]
                throw ValidationError.cycle(names: names)
            }
            visited.insert(nextID)
            hops.append(nextID)
            guard hops.count <= maximumHops else { throw ValidationError.tooDeep }
            current = next
        }
        // 由最外层向内排序，便于逐跳建立连接
        return hops.reversed()
    }

    /// 直接把 `serverID` 作为跳板机引用的服务器列表（删除前需要拦截或清理）。
    static func dependents(of serverID: UUID, nodes: [JumpHostNode]) -> [JumpHostNode] {
        nodes.filter { $0.jumpHostId == serverID }
    }

    /// 判断某服务器是否被其他服务器引用为跳板机。
    static func isReferenced(serverID: UUID, nodes: [JumpHostNode]) -> Bool {
        nodes.contains { $0.jumpHostId == serverID }
    }
}

extension Server {
    var jumpNode: JumpHostResolver.JumpHostNode {
        JumpHostResolver.JumpHostNode(id: id, name: name, jumpHostId: jumpHostId)
    }
}
