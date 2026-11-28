import Foundation
import SwiftData

@MainActor
@Observable
final class TerminalViewModel {
    /// 独立于 Server.id，允许同一服务器同时打开多个终端会话。
    let sessionID = UUID()
    var buffer = TerminalBuffer()
    var currentInput: String = ""
    var commandHistoryIndex: Int = -1
    var isConnecting: Bool = false
    var isConnected: Bool = false
    var errorMessage: String?
    /// 待用户确认的 Host Key 决策（首次信任 / 指纹变更），驱动 UI 弹窗
    var pendingHostKey: HostKeyDecision?
    /// 防止视图多次 .onAppear 导致重复 connect
    private var hasAttemptedConnect = false

    private(set) var server: Server
    private let sshService: SSHService
    private let keychainService: KeychainService
    private var historyService: CommandHistoryService?
    private var modelContext: ModelContext?
    private var commandHistory: [String] = []
    private var startTime: Date?
    private var autoReconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var allowsAutoReconnect = true
    private let maxReconnectAttempts = 3
    private let reconnectDelay: TimeInterval = 2.0
    private let commandCompletionService = CommandCompletionService()

    /// 只生成建议，不在此处发送命令。历史优先，其次为 Quick Commands 与常用命令。
    var commandSuggestions: [String] {
        commandCompletionService.suggestions(
            for: currentInput,
            history: recentCommands,
            quickCommands: quickCommands
        )
    }

    init(server: Server, modelContext: ModelContext? = nil) {
        self.server = server
        let defaults = UserDefaults.standard
        let connectionTimeout = defaults.double(forKey: "ssh_connection_timeout")
        let commandTimeout = defaults.double(forKey: "ssh_command_timeout")
        let config = SSHService.SSHConfig(
            connectionTimeout: connectionTimeout > 0 ? connectionTimeout : 10.0,
            commandTimeout: commandTimeout > 0 ? commandTimeout : 30.0
        )
        self.sshService = SSHService(config: config)
        self.keychainService = KeychainService.shared
        self.modelContext = modelContext
        self.historyService = modelContext.map { CommandHistoryService(modelContext: $0) }

        // 注入 Host Key TOFU 回调 + 加载已信任指纹基线
        self.sshService.onHostKeyDecision = { [weak self] decision in
            Task { @MainActor in self?.pendingHostKey = decision }
        }
        self.sshService.onUnexpectedDisconnect = { [weak self] in
            Task { @MainActor in self?.handleUnexpectedDisconnect() }
        }
        loadTrustedHostKeys()
    }

    /// 视图出现时注入 ModelContext（SwiftUI @State 初始化阶段拿不到 @Environment）。
    /// 只调用一次，绝不重建 ViewModel，避免丢失已建立的连接与历史。
    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        self.historyService = CommandHistoryService(modelContext: modelContext)
        loadTrustedHostKeys()
    }

    /// 从 SwiftData 加载已信任指纹基线，供 SSHService TOFU 比较
    private func loadTrustedHostKeys() {
        guard let modelContext else { return }
        do {
            let entries = try modelContext.fetch(FetchDescriptor<KnownHost>())
            sshService.configureKnownHosts(entries.map { (host: $0.host, port: $0.port, fingerprint: $0.fingerprint) })
        } catch {
            AppLogger.database.error("Failed to load known hosts: \(error.localizedDescription)")
        }
    }

    var sessionState: SessionState {
        if reconnectAttempt > 0, !isConnected {
            return .reconnecting(attempt: reconnectAttempt, maxAttempts: maxReconnectAttempts)
        }
        return sshService.state
    }

    var statusColor: String {
        switch sessionState {
        case .connected: return "#34C759"
        case .connecting, .reconnecting: return "#FF9500"
        case .error: return "#FF3B30"
        case .disconnected: return "#8E8E93"
        }
    }

    var statusText: String {
        sessionState.displayText
    }

    var recentCommands: [String] {
        if let historyService {
            return historyService.getUniqueCommands(for: server.id, limit: 50)
        }
        return commandHistory.reversed()
    }

    /// 删除历史中的单条命令（含所有重复项）
    func deleteHistoryCommand(_ command: String) {
        historyService?.deleteCommand(command, serverId: server.id)
        commandHistory.removeAll { $0 == command }
    }

    var quickCommands: [QuickCommand] {
        guard let modelContext else { return QuickCommand.defaultCommands }
        let descriptor = FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)])
        do {
            let saved = try modelContext.fetch(descriptor)
            return saved.isEmpty ? QuickCommand.defaultCommands : saved
        } catch {
            AppLogger.database.error("Failed to fetch quick commands: \(error.localizedDescription)")
            return QuickCommand.defaultCommands
        }
    }

    /// 同步主题到终端缓冲区（主题切换即时生效）
    func applyTheme(_ theme: TerminalTheme) {
        buffer.applyTheme(theme)
    }

    /// 同步字体到缓冲区，使字号/字体族真正作用到每一行的内嵌属性
    func applyFont(name: String, size: Double) {
        buffer.applyFont(name: name, size: size)
    }

    /// 仅在首次出现时自动连接，避免 onAppear 多次触发重建/重连
    func connectOnce() async {
        guard !hasAttemptedConnect else { return }
        hasAttemptedConnect = true
        await connect()
    }

    func connect() async {
        autoReconnectTask?.cancel()
        autoReconnectTask = nil
        reconnectAttempt = 0
        allowsAutoReconnect = true
        await performConnection()
    }

    /// 每次连接都重新读取 SwiftData 与 Keychain；私钥临时文件仅存在于本次调用作用域。
    private func performConnection() async {
        isConnecting = true
        errorMessage = nil

        // 临时私钥文件的清理闭包（defer 保证所有退出路径都执行）
        var cleanupTempKey: (() -> Void)?
        defer { cleanupTempKey?() }

        do {
            let currentServer = try refreshedServer()
            var password: String?
            var privateKeyPath: String?
            var passphrase: String?

            if currentServer.authMethod == .password {
                password = try keychainService.getPassword(for: currentServer.id)
            } else {
                let credentialID = currentServer.privateKeyCredentialID
                if let keyData = try keychainService.getPrivateKey(for: credentialID) {
                    let keyByteCount = keyData.count
                    passphrase = try keychainService.getPassphrase(for: credentialID)
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(currentServer.id.uuidString)_\(UUID().uuidString)_key")
                    // 在任何文件写入前安装清理逻辑；即使创建、授权或写盘失败也会执行。
                    cleanupTempKey = {
                        do {
                            // 删除前覆写清空，降低临时私钥残留风险
                            try Data(repeating: 0, count: max(keyByteCount, 4096)).write(to: tempURL)
                        } catch {
                            AppLogger.keychain.error("Failed to scrub temp private key: \(error.localizedDescription)")
                        }
                        do {
                            try FileManager.default.removeItem(at: tempURL)
                        } catch {
                            AppLogger.keychain.error("Failed to remove temp private key: \(error.localizedDescription)")
                        }
                    }
                    // 先创建空文件并设置 0600，再写入真实内容，避免默认权限窗口
                    try Data().write(to: tempURL)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
                    try keyData.write(to: tempURL, atomically: false)
                    privateKeyPath = tempURL.path
                }
            }

            try await sshService.connect(to: currentServer, password: password, privateKeyPath: privateKeyPath, passphrase: passphrase)
            try await startShell()

            isConnected = true
            reconnectAttempt = 0
            HapticManager.notification(.success)

            currentServer.lastConnected = Date()
            do {
                try modelContext?.save()
                // 通知列表页刷新排序与「最近连接」时间
                NotificationCenter.default.post(name: .nexusShellDataDidSave, object: currentServer.id)
            } catch {
                AppLogger.database.error("Failed to persist lastConnected: \(error.localizedDescription)")
            }

            buffer.appendOutput(String(localized: "Connected to \(currentServer.displayAddress)\n", comment: "Terminal connection message"))
            buffer.appendOutput(String(localized: "Last login: \(Date().shortFormatted)\n\n", comment: "Terminal last login message"))
        } catch let sshError as SSHError where sshError == .hostKeyPending {
            isConnected = false
            // Host Key 待确认：弹出确认框，不按普通失败处理
            HapticManager.notification(.warning)
        } catch {
            isConnected = false
            sshService.disconnect()
            errorMessage = error.localizedDescription
            HapticManager.notification(.error)
            buffer.appendOutput(String(localized: "Connection failed: \(error.localizedDescription)\n", comment: "Terminal error message"))
        }

        isConnecting = false
    }

    /// 从持久化上下文重新解析当前服务器，确保重试采用最新地址与认证方式。
    private func refreshedServer() throws -> Server {
        guard let modelContext else { return server }
        let serverID = server.id
        do {
            let descriptor = FetchDescriptor<Server>(predicate: #Predicate { $0.id == serverID })
            guard let latest = try modelContext.fetch(descriptor).first else {
                throw SSHError.invalidConfiguration
            }
            server = latest
            return latest
        } catch {
            AppLogger.database.error("Failed to reload server before connecting: \(error.localizedDescription)")
            throw error
        }
    }

    private func handleUnexpectedDisconnect() {
        isConnected = false
        isConnecting = false
        guard allowsAutoReconnect, autoReconnectTask == nil else { return }

        autoReconnectTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.reconnectAttempt < self.maxReconnectAttempts {
                self.reconnectAttempt += 1
                do {
                    try await Task.sleep(nanoseconds: UInt64(self.reconnectDelay * 1_000_000_000))
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }

                await self.performConnection()
                if Task.isCancelled {
                    if self.isConnected {
                        self.sshService.disconnect()
                        self.isConnected = false
                    }
                    break
                }
                if self.isConnected {
                    self.reconnectAttempt = 0
                    self.buffer.appendOutput(String(localized: "\nReconnected.\n", comment: "Terminal reconnect message"))
                    break
                }
                if self.pendingHostKey != nil {
                    self.reconnectAttempt = 0
                    break
                }
            }
            if !self.isConnected { self.reconnectAttempt = 0 }
            self.autoReconnectTask = nil
        }
    }

    func disconnect() {
        allowsAutoReconnect = false
        autoReconnectTask?.cancel()
        autoReconnectTask = nil
        reconnectAttempt = 0
        sshService.disconnect()
        isConnected = false
        isConnecting = false
        pendingHostKey = nil
        buffer.appendOutput(String(localized: "\nConnection closed.\n", comment: "Terminal disconnection message"))
    }

    /// UI 显式手动重连：完整重走最新服务器配置与凭据读取流程。
    func reconnect() async {
        buffer.appendOutput(String(localized: "\nReconnecting manually...\n", comment: "Terminal manual reconnect"))
        await connect()
    }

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

    /// 发送一行输入到 shell。空命令也允许发送（空回车在交互 shell 中是合法输入）。
    func sendCommand(_ command: String) {
        currentInput = ""
        if !command.isEmpty {
            commandHistory.append(command)
            commandHistoryIndex = -1
            startTime = Date()
            saveToHistory(command: command)
        }

        if command == "clear" {
            buffer.clear()
        }

        // 空串也发送换行，交互 shell 会显示新提示符行
        sshService.sendInput(command + "\n")
    }

    func sendSpecialKey(_ key: SpecialKey) {
        sshService.sendInput(key.rawValue)
    }

    /// 发送任意原始字节序列（供工具栏 CTRL 锁定态、常用符号键使用）。
    func sendRaw(_ text: String) {
        sshService.sendInput(text)
    }

    func historyUp() {
        guard !commandHistory.isEmpty, commandHistoryIndex < commandHistory.count - 1 else { return }
        commandHistoryIndex += 1
        currentInput = commandHistory[commandHistory.count - 1 - commandHistoryIndex]
    }

    func historyDown() {
        guard commandHistoryIndex > 0 else {
            commandHistoryIndex = -1
            currentInput = ""
            return
        }
        commandHistoryIndex -= 1
        currentInput = commandHistory[commandHistory.count - 1 - commandHistoryIndex]
    }

    func resizeTerminal(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        buffer.resize(columns: width, rows: height)
        sshService.resizeTerminal(width: width, height: height)
    }

    private func startShell() async throws {
        try await sshService.startShell { [weak self] output in
            Task { @MainActor in
                self?.buffer.appendOutput(output)
            }
        }
    }

    private func saveToHistory(command: String, output: String = "") {
        guard let historyService else { return }
        let duration = startTime.map { Date().timeIntervalSince($0) } ?? 0
        historyService.saveCommand(command, serverId: server.id, output: output, duration: duration)
    }
}

enum SpecialKey: String, CaseIterable {
    case escape = "\u{1B}"
    case tab = "\t"
    case ctrlC = "\u{03}"
    case ctrlD = "\u{04}"
    case ctrlZ = "\u{1A}"
    case arrowUp = "\u{1B}[A"
    case arrowDown = "\u{1B}[B"
    case arrowRight = "\u{1B}[C"
    case arrowLeft = "\u{1B}[D"

    var displayName: String {
        switch self {
        case .escape: return String(localized: "ESC", comment: "Special key label")
        case .tab: return String(localized: "Tab", comment: "Special key label")
        case .ctrlC: return String(localized: "Ctrl+C", comment: "Special key label")
        case .ctrlD: return String(localized: "Ctrl+D", comment: "Special key label")
        case .ctrlZ: return String(localized: "Ctrl+Z", comment: "Special key label")
        case .arrowUp: return "↑"
        case .arrowDown: return "↓"
        case .arrowRight: return "→"
        case .arrowLeft: return "←"
        }
    }
}
