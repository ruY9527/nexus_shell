import Foundation
import SwiftData

/// 图表消费的单个时间点（由相邻 MonitorSample 差分生成）。
struct MonitorChartPoint: Identifiable, Sendable {
    let id: Date
    let timestamp: Date
    let cpuPercent: Double?
    let memoryPercent: Double?
    let netRxBytesPerSecond: Double?
    let netTxBytesPerSecond: Double?
    let diskReadBytesPerSecond: Double?
    let diskWriteBytesPerSecond: Double?
}

/// 实时服务器资源监控仪表盘的状态编排。
///
/// 职责边界：
/// - 独立持有 `ServerMonitorService`，不干扰终端 PTY 会话。
/// - 维护最近 60 个样本的滑动窗口与差分曲线数据。
/// - 处理 TOFU 主机密钥确认、轮询启停、进程排序过滤与受控信号发送。
@MainActor
@Observable
final class ServerMonitorViewModel {
    static let maxHistoryCount = 60

    let server: Server
    var connectionState: MonitorConnectionState = .disconnected
    var refreshInterval: MonitorRefreshInterval
    var samples: [MonitorSample] = []
    var chartPoints: [MonitorChartPoint] = []
    var latestSample: MonitorSample?
    var lastLatencyMs: Int?
    var lastSampleDate: Date?
    var pendingHostKey: HostKeyDecision?
    var processSortKey: ProcessSortKey = .cpu
    var processFilter: String = ""
    var isSendingSignal: Bool = false
    var actionFeedback: String?
    var actionError: String?

    private var modelContext: ModelContext?
    private var service: ServerMonitorService?
    private var pollingTask: Task<Void, Never>?
    private var isPausedByUser: Bool = false
    private var isActive: Bool = false

    init(server: Server) {
        self.server = server
        let saved = UserDefaults.standard.double(forKey: AppDefaults.Keys.monitorRefreshInterval)
        self.refreshInterval = MonitorRefreshInterval(rawValue: saved) ?? .twoSeconds
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var isPaused: Bool { isPausedByUser }

    var latestPoint: MonitorChartPoint? { chartPoints.last }

    var filteredProcesses: [ProcessInfoItem] {
        guard let processes = latestSample?.processes else { return [] }
        let sorted = ServerMonitorParser.sortedProcesses(processes, by: processSortKey)
        let query = processFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.command.lowercased().contains(query) ||
            $0.user.lowercased().contains(query) ||
            String($0.pid).contains(query)
        }
    }

    // MARK: - 生命周期与轮询

    func start() async {
        isActive = true
        guard !isPausedByUser else {
            connectionState = .paused
            return
        }
        await connectAndPoll()
    }

    func stop() {
        isActive = false
        pollingTask?.cancel()
        pollingTask = nil
        service?.stop()
        service = nil
        if connectionState != .paused {
            connectionState = .disconnected
        }
    }

    func handleSceneInactive() {
        pollingTask?.cancel()
        pollingTask = nil
        if case .connected = connectionState {
            connectionState = .paused
        }
    }

    func handleSceneActive() {
        guard isActive, !isPausedByUser else { return }
        if service != nil {
            connectionState = .connected
            startPollingLoop()
        } else {
            Task { await connectAndPoll() }
        }
    }

    func togglePause() {
        isPausedByUser.toggle()
        if isPausedByUser {
            pollingTask?.cancel()
            pollingTask = nil
            connectionState = .paused
        } else {
            if service != nil {
                connectionState = .connected
                startPollingLoop()
            } else {
                Task { await connectAndPoll() }
            }
        }
    }

    func setRefreshInterval(_ interval: MonitorRefreshInterval) {
        refreshInterval = interval
        UserDefaults.standard.set(interval.rawValue, forKey: AppDefaults.Keys.monitorRefreshInterval)
        if !isPausedByUser, service != nil {
            startPollingLoop()
        }
    }

    func retry() async {
        isPausedByUser = false
        pendingHostKey = nil
        await connectAndPoll()
    }

    // MARK: - 连接与 TOFU

    private func connectAndPoll() async {
        pollingTask?.cancel()
        pollingTask = nil
        service?.stop()
        service = nil

        guard let modelContext else {
            connectionState = .failed(String(localized: "Missing data context", comment: "Monitor error"))
            return
        }

        connectionState = .connecting
        let monitorService = ServerMonitorService()
        monitorService.onHostKeyDecision = { [weak self] decision in
            guard let self else { return }
            self.pendingHostKey = decision
        }
        self.service = monitorService

        do {
            let allServers = try modelContext.fetch(FetchDescriptor<Server>())
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHost>())
                .map { (host: $0.host, port: $0.port, fingerprint: $0.fingerprint) }
            let credentials = try ServerCredentialBuilder.build(
                for: server,
                allServers: allServers,
                modelContext: modelContext,
                keyPrefix: "monitor"
            )
            let target = SSHConnectionTarget(host: server.host, port: server.port, username: server.username)
            try await monitorService.establish(target: target, credentials: credentials, knownHosts: knownHosts)

            guard isActive, !isPausedByUser else {
                monitorService.stop()
                self.service = nil
                return
            }

            // 重连后重置差分基线，避免跨会话计数器跳变
            samples.removeAll()
            chartPoints.removeAll()
            connectionState = .connected
            await performSingleSample()
            startPollingLoop()
        } catch {
            monitorService.stop()
            self.service = nil
            if pendingHostKey != nil {
                connectionState = .disconnected
            } else {
                AppLogger.monitor.error("Monitor connect failed: \(error.localizedDescription, privacy: .public)")
                connectionState = .failed(error.localizedDescription)
            }
        }
    }

    func trustHostKeyAndReconnect(_ decision: HostKeyDecision) async {
        let host: String
        let port: Int
        let fingerprint: String
        switch decision {
        case .newHost(let h, let p, let f), .changed(let h, let p, _, let f):
            host = h; port = p; fingerprint = f
        }

        guard let modelContext else {
            connectionState = .failed(String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error"))
            return
        }

        do {
            let targetHost = host
            let targetPort = port
            let existing = try modelContext.fetch(
                FetchDescriptor<KnownHost>(predicate: #Predicate { $0.host == targetHost && $0.port == targetPort })
            ).first
            if let existing {
                existing.fingerprint = fingerprint
                existing.lastSeenAt = Date()
            } else {
                modelContext.insert(KnownHost(host: host, port: port, fingerprint: fingerprint))
            }
            try modelContext.save()
        } catch {
            AppLogger.database.error("Monitor failed to persist known host: \(error.localizedDescription, privacy: .public)")
            connectionState = .failed(String(localized: "Could not save host key. Connection remains blocked.", comment: "Host key persistence error"))
            return
        }

        pendingHostKey = nil
        await connectAndPoll()
    }

    func rejectHostKey() {
        pendingHostKey = nil
        service?.stop()
        service = nil
        connectionState = .failed(String(localized: "Host key rejected. Connection blocked.", comment: "Monitor host key rejected"))
    }

    // MARK: - 采样循环与差分

    private func startPollingLoop() {
        pollingTask?.cancel()
        let intervalNanos = UInt64(refreshInterval.rawValue * 1_000_000_000)
        pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isActive, !self.isPausedByUser {
                try? await Task.sleep(nanoseconds: intervalNanos)
                guard !Task.isCancelled, self.isActive, !self.isPausedByUser else { break }
                await self.performSingleSample()
            }
        }
    }

    func performSingleSample() async {
        guard let service else { return }
        let started = Date()
        do {
            let sample = try await service.sample(capturedAt: started)
            guard isActive else { return }
            lastLatencyMs = max(0, Int(Date().timeIntervalSince(started) * 1000))
            lastSampleDate = sample.capturedAt
            appendSample(sample)
            if case .failed = connectionState {
                connectionState = .connected
            }
        } catch {
            guard isActive, !Task.isCancelled else { return }
            AppLogger.monitor.error("Monitor sample failed: \(error.localizedDescription, privacy: .public)")
            connectionState = .failed(error.localizedDescription)
            pollingTask?.cancel()
            pollingTask = nil
        }
    }

    private func appendSample(_ sample: MonitorSample) {
        let previous = samples.last
        samples.append(sample)
        if samples.count > Self.maxHistoryCount {
            samples.removeFirst(samples.count - Self.maxHistoryCount)
        }
        latestSample = sample

        var cpuPercent: Double?
        var netRx: Double?
        var netTx: Double?
        var diskRead: Double?
        var diskWrite: Double?

        if let previous {
            let dt = sample.capturedAt.timeIntervalSince(previous.capturedAt)
            if let prevCPU = previous.cpuTicks, let currCPU = sample.cpuTicks,
               let ratio = ServerMonitorParser.cpuUsageRatio(previous: prevCPU, current: currCPU) {
                cpuPercent = ratio * 100
            }
            if let prevNet = previous.network, let currNet = sample.network {
                let rates = ServerMonitorParser.networkRate(previous: prevNet, current: currNet, elapsedSeconds: dt)
                netRx = rates.rxBytesPerSecond
                netTx = rates.txBytesPerSecond
            }
            if let prevDisk = previous.diskIO, let currDisk = sample.diskIO {
                let rates = ServerMonitorParser.diskRate(previous: prevDisk, current: currDisk, elapsedSeconds: dt)
                diskRead = rates.readBytesPerSecond
                diskWrite = rates.writeBytesPerSecond
            }
        }

        let point = MonitorChartPoint(
            id: sample.capturedAt,
            timestamp: sample.capturedAt,
            cpuPercent: cpuPercent,
            memoryPercent: sample.memory.map { $0.usageRatio * 100 },
            netRxBytesPerSecond: netRx,
            netTxBytesPerSecond: netTx,
            diskReadBytesPerSecond: diskRead,
            diskWriteBytesPerSecond: diskWrite
        )
        chartPoints.append(point)
        if chartPoints.count > Self.maxHistoryCount {
            chartPoints.removeFirst(chartPoints.count - Self.maxHistoryCount)
        }
    }

    // MARK: - 安全进程信号

    func sendSignal(_ signal: ProcessSignal, to process: ProcessInfoItem) async {
        guard let service else { return }
        guard process.pid > 1 else {
            actionError = ServerMonitorError.unsafeProcessIdentifier(process.pid).errorDescription
            return
        }
        isSendingSignal = true
        defer { isSendingSignal = false }

        do {
            try await service.sendSignal(pid: process.pid, signal: signal)
            HapticManager.notification(.success)
            actionFeedback = String(localized: "Sent \(signal.signalName) to PID \(process.pid)", comment: "Monitor signal sent")
            await performSingleSample()
        } catch {
            HapticManager.notification(.error)
            actionError = error.localizedDescription
        }
    }
}
