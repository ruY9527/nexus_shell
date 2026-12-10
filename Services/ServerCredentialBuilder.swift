import Foundation
import SwiftData

/// 一台服务器的完整连接凭据快照（含跳板机链路与临时私钥清理器）。
///
/// 统一收口「Keychain 读取 + 跳板机链路解析 + 临时私钥落盘」，避免在各 ViewModel 复制粘贴。
@MainActor
struct ServerCredentials {
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
    let jumps: [SSHJumpTarget]
    /// 必须在连接结束（或失败）后调用，覆写清零并删除本次创建的临时私钥文件。
    let cleanup: () -> Void
}

@MainActor
enum ServerCredentialBuilder {
    /// - Parameters:
    ///   - server: 目标服务器
    ///   - allServers: 用于解析跳板机链路的全量服务器
    ///   - modelContext: 用于判断密钥是否需要口令
    ///   - keyPrefix: 临时私钥文件名前缀，便于定位来源
    static func build(
        for server: Server,
        allServers: [Server],
        modelContext: ModelContext? = nil,
        keyPrefix: String = "nx"
    ) throws -> ServerCredentials {
        let chain = try JumpHostResolver.chain(for: server.id, nodes: allServers.map(\.jumpNode))
        let hopResult = try makeJumps(
            chain: chain,
            allServers: allServers,
            modelContext: modelContext,
            keyPrefix: "\(keyPrefix)_jump"
        )
        var tempPaths = hopResult.tempPaths
        let own = try makeSingle(target: server, prefix: keyPrefix, modelContext: modelContext, tempPaths: &tempPaths)

        return ServerCredentials(
            password: own.password,
            privateKeyPath: own.privateKeyPath,
            passphrase: own.passphrase,
            jumps: hopResult.jumps,
            cleanup: {
                for path in tempPaths { TemporaryPrivateKeyFile.cleanup(path: path) }
            }
        )
    }

    /// 由跳板机链路（最外层 → 最靠近目标）构建每一跳的凭据快照。
    static func makeJumps(
        chain: [UUID],
        allServers: [Server],
        modelContext: ModelContext?,
        keyPrefix: String
    ) throws -> (jumps: [SSHJumpTarget], tempPaths: [String]) {
        var tempPaths: [String] = []
        var jumps: [SSHJumpTarget] = []
        for hopID in chain {
            guard let hop = allServers.first(where: { $0.id == hopID }) else { continue }
            let credentials = try makeSingle(
                target: hop,
                prefix: keyPrefix,
                modelContext: modelContext,
                tempPaths: &tempPaths
            )
            jumps.append(SSHJumpTarget(
                connection: SSHConnectionTarget(host: hop.host, port: hop.port, username: hop.username),
                password: credentials.password,
                privateKeyPath: credentials.privateKeyPath,
                passphrase: credentials.passphrase
            ))
        }
        return (jumps, tempPaths)
    }

    private struct Single {
        let password: String?
        let privateKeyPath: String?
        let passphrase: String?
    }

    private static func makeSingle(
        target: Server,
        prefix: String,
        modelContext: ModelContext?,
        tempPaths: inout [String]
    ) throws -> Single {
        switch target.authMethod {
        case .password:
            return Single(
                password: try KeychainService.shared.getPassword(for: target.id),
                privateKeyPath: nil,
                passphrase: nil
            )
        case .privateKey:
            let credentialID = target.privateKeyCredentialID
            let passphrase = try resolvePassphrase(credentialID: credentialID, modelContext: modelContext)
            guard let keyData = try KeychainService.shared.getPrivateKey(for: credentialID) else {
                return Single(password: nil, privateKeyPath: nil, passphrase: passphrase)
            }
            let path = try TemporaryPrivateKeyFile.create(keyData, prefix: prefix)
            tempPaths.append(path)
            return Single(password: nil, privateKeyPath: path, passphrase: passphrase)
        }
    }

    /// 只有标记为「受口令保护」的密钥才读取并传递 passphrase，避免给未加密私钥塞口令。
    private static func resolvePassphrase(credentialID: UUID, modelContext: ModelContext?) throws -> String? {
        if let modelContext {
            let identifier = credentialID
            let descriptor = FetchDescriptor<SSHKey>(predicate: #Predicate { $0.id == identifier })
            if let record = try? modelContext.fetch(descriptor).first {
                return record.isPassphraseProtected
                    ? try KeychainService.shared.getPassphrase(for: credentialID)
                    : nil
            }
        }
        return try KeychainService.shared.getPassphrase(for: credentialID)
    }
}
