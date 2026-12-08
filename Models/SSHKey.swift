import Foundation
import SwiftData

/// SSH Key Vault 的非敏感元数据；私钥与 passphrase 始终只存 Keychain。
@Model
final class SSHKey: Identifiable {
    var id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date
    /// true 表示私钥本身由 OpenSSH 加密，连接时必须传入 Keychain 中的 passphrase。
    /// App 内生成的密钥为未加密 OpenSSH 格式，此值为 false（可选 passphrase 仅作为独立 Keychain 项保存）。
    var isPassphraseProtected: Bool = false

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        isPassphraseProtected: Bool = false
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isPassphraseProtected = isPassphraseProtected
    }

}
