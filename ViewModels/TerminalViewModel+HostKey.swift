import Foundation
import SwiftData

/// Host Key TOFU 决策持久化与重连。
@MainActor
extension TerminalViewModel {
    // MARK: - Host Key TOFU

    /// 用户确认信任（首次保存 / 变更接受），持久化 KnownHost 并重连
    func trustHostKeyAndReconnect(_ decision: HostKeyDecision) async {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }

        // 必须先持久化信任基线；失败时保持阻断，不加入运行时信任。
        guard let modelContext else {
            buffer.appendOutput("\n" + String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error") + "\n")
            return
        }
        do {
            let existing = try modelContext.fetch(FetchDescriptor<KnownHost>(predicate: #Predicate { $0.host == host && $0.port == port })).first
            if let existing {
                existing.fingerprint = fingerprint
                existing.lastSeenAt = Date()
            } else {
                modelContext.insert(KnownHost(host: host, port: port, fingerprint: fingerprint))
            }
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to persist known host: \(error.localizedDescription)")
            buffer.appendOutput("\n" + String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error") + " " + error.localizedDescription + "\n")
            return
        }

        sshService.rememberFingerprint(host: host, port: port, fingerprint: fingerprint)
        pendingHostKey = nil
        // 用户确认后重新发起连接（指纹已被信任，不会再被阻断）
        await connect()
    }

    /// 用户拒绝指纹：保持阻断，清理待确认状态
    func rejectHostKey() {
        pendingHostKey = nil
        buffer.appendOutput(String(localized: "\nHost key rejected. Connection blocked.\n", comment: "Terminal host key rejected"))
    }
}
