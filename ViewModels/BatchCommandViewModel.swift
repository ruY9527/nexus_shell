import Foundation
import SwiftData

@MainActor
@Observable
final class BatchCommandViewModel {
    var selectedServerIDs: Set<UUID> = []
    var command = ""
    var results: [BatchCommandResult] = []
    var isRunning = false
    var errorMessage: String?
    /// 结果筛选与搜索（只影响展示，不影响执行）
    var resultFilter: BatchResultFilter = .all
    var resultSearchText = ""
    /// 最近一次实际执行的命令快照，供 Markdown 报告使用（用户可能在执行后继续编辑输入框）。
    private(set) var lastRunCommand = ""
    private(set) var lastRunAt: Date?

    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    // MARK: - 选择

    func toggle(_ server: Server) {
        if selectedServerIDs.contains(server.id) { selectedServerIDs.remove(server.id) }
        else { selectedServerIDs.insert(server.id) }
    }

    func selectAll(_ servers: [Server]) {
        selectedServerIDs.formUnion(servers.map(\.id))
    }

    func deselectAll() {
        selectedServerIDs.removeAll()
    }

    /// 勾选/取消某个分组的全部服务器（`nil` 表示未分组）。
    func toggle(groupID: UUID?, servers: [Server]) {
        let ids = Set(servers.filter { $0.groupId == groupID }.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedServerIDs) {
            selectedServerIDs.subtract(ids)
        } else {
            selectedServerIDs.formUnion(ids)
        }
    }

    /// 勾选/取消带某个标签的全部服务器。
    func toggle(tag: String, servers: [Server]) {
        let ids = Set(servers.filter { $0.tags.contains(tag) }.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedServerIDs) {
            selectedServerIDs.subtract(ids)
        } else {
            selectedServerIDs.formUnion(ids)
        }
    }

    /// 目标列表里可用的标签（去重排序）。
    func availableTags(_ servers: [Server]) -> [String] {
        Array(Set(servers.flatMap(\.tags))).sorted()
    }

    // MARK: - 执行

    func run(servers: [Server]) async {
        let selected = servers.filter { selectedServerIDs.contains($0.id) }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty, !trimmed.isEmpty else { return }
        isRunning = true
        results = []
        lastRunCommand = trimmed
        lastRunAt = Date()
        var cleanupHandlers: [() -> Void] = []
        defer {
            cleanupHandlers.forEach { $0() }
            isRunning = false
        }

        do {
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
            let fingerprints = Dictionary(knownHosts.map { ("\($0.host):\($0.port)", $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
            var targets: [BatchCommandTarget] = []
            var preparationResults: [BatchCommandResult] = []
            for server in selected {
                do {
                    let password = server.authMethod == .password ? try KeychainService.shared.getPassword(for: server.id) : nil
                    let credentialID = server.privateKeyCredentialID
                    let passphrase = server.authMethod == .privateKey ? try KeychainService.shared.getPassphrase(for: credentialID) : nil
                    var keyPath: String?
                    if server.authMethod == .privateKey, let keyData = try KeychainService.shared.getPrivateKey(for: credentialID) {
                        let path = try TemporaryPrivateKeyFile.create(keyData, prefix: "nx_batch")
                        cleanupHandlers.append { TemporaryPrivateKeyFile.cleanup(path: path) }
                        keyPath = path
                    }
                    targets.append(BatchCommandTarget(id: server.id, name: server.name,
                        connection: SSHConnectionTarget(host: server.host, port: server.port, username: server.username),
                        password: password, privateKeyPath: keyPath,
                        passphrase: passphrase, knownFingerprints: fingerprints))
                } catch {
                    AppLogger.keychain.error("Batch credential preparation failed for \(server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    preparationResults.append(BatchCommandResult(id: server.id, serverName: server.name, output: "",
                        error: String(localized: "Could not load stored credentials", comment: "Batch credential error"), duration: 0))
                }
            }
            let commandResults = await BatchCommandService.run(targets: targets, command: trimmed)
            results = preparationResults + commandResults
            // 只推送计数与耗时；命令输出/凭据绝不进通知正文。
            // 前台运行时系统不展示横幅，切后台完成才会看到摘要。
            let succeeded = commandResults.filter(\.succeeded).count
            NotificationService.shared.notifyBatchCompletion(
                succeeded: succeeded,
                failed: results.count - succeeded,
                duration: Date().timeIntervalSince(lastRunAt ?? Date())
            )
        } catch {
            AppLogger.database.error("Batch host trust lookup failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to prepare batch command", comment: "Batch preparation error") + ": " + error.localizedDescription
        }
    }

    // MARK: - 结果

    var succeededCount: Int { results.filter(\.succeeded).count }
    var failedCount: Int { results.count - succeededCount }

    /// 按状态筛选 + 服务器名/输出关键字搜索。
    var filteredResults: [BatchCommandResult] {
        let keyword = resultSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return results.filter { result in
            guard resultFilter.matches(result) else { return false }
            guard !keyword.isEmpty else { return true }
            return result.serverName.localizedCaseInsensitiveContains(keyword)
                || result.output.localizedCaseInsensitiveContains(keyword)
                || (result.error?.localizedCaseInsensitiveContains(keyword) ?? false)
        }
    }

    /// 单台结果复制文本：服务器名 + 状态 + 输出/错误（不含地址与凭据）。
    func copyText(for result: BatchCommandResult) -> String {
        let status = result.succeeded
            ? String(localized: "OK", comment: "Batch result status")
            : String(localized: "Failed", comment: "Batch result status")
        let body = result.error ?? result.output
        return """
        \(result.serverName) · \(status) · \(BatchReportBuilder.durationText(result.duration))
        \(BatchReportBuilder.sanitize(body))
        """
    }

    func markdownReport() -> String {
        BatchReportBuilder.markdown(
            command: lastRunCommand.isEmpty ? command : lastRunCommand,
            runAt: lastRunAt ?? Date(),
            results: results
        )
    }
}
