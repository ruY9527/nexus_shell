import Foundation
import SwiftData

/// SSH Key Vault 的非敏感元数据；私钥与 passphrase 始终只存 Keychain。
@Model
final class SSHKey: Identifiable {
    var id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

}
