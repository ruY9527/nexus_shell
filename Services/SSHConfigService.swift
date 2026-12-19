import Foundation
import SwiftData

/// 从 OpenSSH `~/.ssh/config` 解析出的单条非敏感主机条目。
/// 安全边界：绝不读取或持久化本地私钥路径与凭据内容。
struct SSHConfigEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    var alias: String
    var hostName: String
    var user: String?
    var port: Int
    var proxyJump: String?
    /// 仅记录是否声明了 `IdentityFile`，用于在 UI 提示用户前往 Key Vault 导入绑定。
    var hasIdentityFile: Bool

    init(
        id: UUID = UUID(),
        alias: String,
        hostName: String,
        user: String? = nil,
        port: Int = 22,
        proxyJump: String? = nil,
        hasIdentityFile: Bool = false
    ) {
        self.id = id
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.proxyJump = proxyJump
        self.hasIdentityFile = hasIdentityFile
    }

    var displayAddress: String {
        let userPrefix = (user?.isEmpty == false) ? "\(user!)@" : ""
        return port == 22 ? "\(userPrefix)\(hostName)" : "\(userPrefix)\(hostName):\(port)"
    }
}

struct SSHConfigImportSummary: Equatable, Sendable {
    let insertedCount: Int
    let skippedCount: Int
    let linkedJumpCount: Int
}

enum SSHConfigService {
    // MARK: - 解析

    /// 解析 OpenSSH `config` 文本。跳过注释、`Match` 块及含通配符/否定的 `Host` 模式。
    static func parse(_ text: String) -> [SSHConfigEntry] {
        var entries: [SSHConfigEntry] = []
        var activeAliases: [String] = []
        var hostName: String?
        var user: String?
        var port: Int = 22
        var proxyJump: String?
        var hasIdentityFile = false

        func flush() {
            guard !activeAliases.isEmpty else { return }
            for alias in activeAliases {
                let resolvedHost = (hostName?.isEmpty == false) ? hostName! : alias
                entries.append(SSHConfigEntry(
                    alias: alias,
                    hostName: resolvedHost,
                    user: user,
                    port: port,
                    proxyJump: proxyJump,
                    hasIdentityFile: hasIdentityFile
                ))
            }
            activeAliases = []
            hostName = nil
            user = nil
            port = 22
            proxyJump = nil
            hasIdentityFile = false
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let (keyword, value) = splitDirective(trimmed) else { continue }

            switch keyword.lowercased() {
            case "host":
                flush()
                let patterns = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                activeAliases = patterns.filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
            case "match":
                flush()
            case "hostname":
                guard !activeAliases.isEmpty else { continue }
                hostName = value
            case "user":
                guard !activeAliases.isEmpty else { continue }
                user = value
            case "port":
                guard !activeAliases.isEmpty else { continue }
                if let parsed = Int(value), (1...65535).contains(parsed) {
                    port = parsed
                }
            case "proxyjump":
                guard !activeAliases.isEmpty else { continue }
                if value.lowercased() != "none" {
                    proxyJump = value
                }
            case "identityfile":
                guard !activeAliases.isEmpty else { continue }
                hasIdentityFile = true
            default:
                continue
            }
        }
        flush()
        return entries
    }

    private static func splitDirective(_ line: String) -> (String, String)? {
        // 支持 "Key Value" 与 "Key=Value" 两种标准语法
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "="))
        guard let range = line.rangeOfCharacter(from: separators) else { return nil }
        let key = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        var value = String(line[range.upperBound...]).trimmingCharacters(in: separators)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        guard !key.isEmpty, !value.isEmpty else { return nil }
        return (key, value)
    }

    // MARK: - 脱敏导出

    /// 导出为标准 OpenSSH `~/.ssh/config` 格式（不包含任何密码、私钥或路径）。
    static func export(servers: [Server]) -> String {
        let aliasByID = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, sanitizeAlias($0.name, fallback: $0.host)) })
        var lines: [String] = [
            "# Exported by Nexus Shell (sanitized, no credentials or key paths)"
        ]

        for server in servers {
            let alias = aliasByID[server.id] ?? sanitizeAlias(server.name, fallback: server.host)
            lines.append("")
            lines.append("Host \(alias)")
            lines.append("    HostName \(server.host)")
            if !server.username.isEmpty {
                lines.append("    User \(server.username)")
            }
            if server.port != 22 {
                lines.append("    Port \(server.port)")
            }
            if let jumpID = server.jumpHostId, let jumpAlias = aliasByID[jumpID] {
                lines.append("    ProxyJump \(jumpAlias)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func sanitizeAlias(_ name: String, fallback: String) -> String {
        let source = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = source.isEmpty ? fallback : source
        let collapsed = base
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: "-")
        return collapsed.isEmpty ? fallback : collapsed
    }

    // MARK: - 写入 SwiftData

    @MainActor
    static func importEntries(
        _ entries: [SSHConfigEntry],
        existingServers: [Server],
        modelContext: ModelContext
    ) throws -> SSHConfigImportSummary {
        var existingKeys = Set(existingServers.map { duplicateKey(host: $0.host, port: $0.port, user: $0.username) })
        var serverByAlias: [String: Server] = [:]
        for server in existingServers {
            serverByAlias[server.name.lowercased()] = server
            serverByAlias[sanitizeAlias(server.name, fallback: server.host).lowercased()] = server
        }

        var inserted: [(SSHConfigEntry, Server)] = []
        var skipped = 0

        for entry in entries {
            let user = entry.user ?? ""
            let key = duplicateKey(host: entry.hostName, port: entry.port, user: user)
            if existingKeys.contains(key) {
                skipped += 1
                continue
            }
            let server = Server(
                name: entry.alias,
                host: entry.hostName,
                port: entry.port,
                username: user,
                authMethod: entry.hasIdentityFile ? .privateKey : .password
            )
            modelContext.insert(server)
            existingKeys.insert(key)
            serverByAlias[entry.alias.lowercased()] = server
            inserted.append((entry, server))
        }

        // 解析单跳 ProxyJump（以逗号分隔时取首跳匹配；复杂链可在编辑页微调）
        var linkedJumps = 0
        for (entry, server) in inserted {
            guard let rawJump = entry.proxyJump, !rawJump.isEmpty else { continue }
            let firstHop = rawJump.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            let hopAlias = firstHop.split(separator: "@").last.map { String($0) } ?? firstHop
            if let jumpTarget = serverByAlias[hopAlias.lowercased()], jumpTarget.id != server.id {
                server.jumpHostId = jumpTarget.id
                linkedJumps += 1
            }
        }

        if !inserted.isEmpty {
            try modelContext.save()
            NotificationCenter.default.post(name: .nexusShellDataDidSave, object: nil)
        }
        return SSHConfigImportSummary(insertedCount: inserted.count, skippedCount: skipped, linkedJumpCount: linkedJumps)
    }

    private static func duplicateKey(host: String, port: Int, user: String) -> String {
        "\(user.lowercased())@\(host.lowercased()):\(port)"
    }
}
