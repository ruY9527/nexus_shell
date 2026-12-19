import Foundation

// MARK: - 错误定义

enum ServerMonitorError: LocalizedError {
    /// PID <= 1 为系统核心进程，信号命令构造阶段硬拦截
    case unsafeProcessIdentifier(Int)
    /// kill 非零退出（不存在 / 权限不足等），detail 为受控回显的 stderr 片段
    case signalFailure(String)

    var errorDescription: String? {
        switch self {
        case .unsafeProcessIdentifier(let pid):
            return String(localized: "Only user processes (PID greater than 1) can receive signals. Refused PID \(pid).", comment: "Signal safety guard")
        case .signalFailure(let detail):
            let reason = detail.isEmpty ? String(localized: "Unknown error", comment: "Signal failure detail fallback") : detail
            return String(localized: "Signal delivery failed: \(reason)", comment: "Signal delivery failure")
        }
    }
}

// MARK: - 采集命令与解析（全部为纯函数，可 100% 单测）

/// 实时采样采集、分段解析、差分速率计算与安全信号命令构造。
///
/// 红线：
/// - 所有命令只读，绝不写文件 / 改系统状态；进程信号命令仅接受强类型 Int + ProcessSignal，
///   先硬拦截 PID <= 1，固定输出 `kill -s NAME <pid>`，绝不拼接自由文本。
enum ServerMonitorParser {
    // MARK: 分段标记

    static let markerSystem = "@@NX_SYS"
    static let markerCPUStat = "@@NX_STAT"
    static let markerLoadAverage = "@@NX_LOAD"
    static let markerUptime = "@@NX_UPTIME"
    static let markerMemory = "@@NX_MEM"
    static let markerNetwork = "@@NX_NET"
    static let markerDiskIO = "@@NX_DISK_IO"
    static let markerDF = "@@NX_DF"
    static let markerProcesses = "@@NX_PS"

    /// 单次合并只读采样命令：一条 exec 完成全部采集，分段标记切分输出。
    /// BusyBox / BSD `ps` 不支持 `--sort` 时整体回退到无排序版本，由客户端统一排序。
    static let sampleCommand: String = """
    echo "\(markerSystem)"; uname -sr 2>/dev/null; getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null
    echo "\(markerCPUStat)"; head -n 1 /proc/stat 2>/dev/null
    echo "\(markerLoadAverage)"; cat /proc/loadavg 2>/dev/null
    echo "\(markerUptime)"; cat /proc/uptime 2>/dev/null
    echo "\(markerMemory)"; grep -E '^(MemTotal|MemAvailable|MemFree|Buffers|Cached|SwapTotal|SwapFree):' /proc/meminfo 2>/dev/null
    echo "\(markerNetwork)"; cat /proc/net/dev 2>/dev/null
    echo "\(markerDiskIO)"; cat /proc/diskstats 2>/dev/null
    echo "\(markerDF)"; df -kP 2>/dev/null
    echo "\(markerProcesses)"; (ps -eo pid,user,pcpu,pmem,rss,comm,args --sort=-pcpu 2>/dev/null | head -n 26) || (ps -eo pid,user,pcpu,pmem,rss,comm 2>/dev/null | head -n 40)
    """

    // MARK: 入口：整段输出 → MonitorSample

    static func parseSample(_ output: String, capturedAt: Date = Date()) -> MonitorSample {
        let sections = splitSections(output)
        return MonitorSample(
            capturedAt: capturedAt,
            system: parseSystemInfo(sections[markerSystem] ?? []),
            cpuTicks: (sections[markerCPUStat] ?? []).compactMap { CPUTicks.parse(line: $0) }.first,
            loadAverage1: firstLoadValue(sections[markerLoadAverage] ?? [], at: 0),
            loadAverage5: firstLoadValue(sections[markerLoadAverage] ?? [], at: 1),
            loadAverage15: firstLoadValue(sections[markerLoadAverage] ?? [], at: 2),
            uptimeSeconds: parseUptimeSeconds(lines: sections[markerUptime] ?? []),
            memory: parseMemory(lines: sections[markerMemory] ?? []),
            network: parseNetwork(text: sections[markerNetwork]?.joined(separator: "\n")),
            diskIO: parseDiskIO(text: sections[markerDiskIO]?.joined(separator: "\n")),
            mounts: parseMounts(text: sections[markerDF]?.joined(separator: "\n")),
            processes: parseProcesses(text: sections[markerProcesses]?.joined(separator: "\n"))
        )
    }

    /// 按 `@@NX_*` 标记行切分输出段；未知标记行开启新段（防御性忽略其内容之外的噪音）。
    static func splitSections(_ output: String) -> [String: [String]] {
        var sections: [String: [String]] = [:]
        var currentMarker: String?
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("@@NX_") {
                currentMarker = trimmed
                sections[trimmed] = []
            } else if let marker = currentMarker {
                sections[marker, default: []].append(trimmed)
            }
        }
        return sections
    }

    // MARK: 分段解析

    static func parseSystemInfo(lines: [String]) -> SystemInfo? {
        var info = SystemInfo()
        guard !lines.isEmpty else { return nil }
        if let first = lines.first, !first.isEmpty {
            info.kernelRelease = first
        }
        if lines.count > 1 { info.cpuCount = Int(lines[1]) }
        return info
    }

    static func parseLoadAverage(_ line: String) -> (Double, Double, Double)? {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count >= 3,
              let l1 = Double(fields[0]),
              let l5 = Double(fields[1]),
              let l15 = Double(fields[2]) else { return nil }
        return (l1, l5, l15)
    }

    private static func firstLoadValue(_ lines: [String], at index: Int) -> Double? {
        guard let line = lines.first else { return nil }
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard index < fields.count else { return nil }
        return Double(fields[index])
    }

    static func parseUptimeSeconds(lines: [String]) -> Int? {
        guard let first = lines.first else { return nil }
        let fields = first.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let seconds = Double(fields.first ?? "") else { return nil }
        return max(Int(seconds), 0)
    }

    static func parseMemory(lines: [String]) -> MemorySnapshot? {
        var values: [String: Int] = [:]
        for line in lines {
            // 形如 "MemTotal:       16342752 kB"
            let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let digits = parts[1].trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            if let value = Int(digits) { values[parts[0].trimmingCharacters(in: .whitespaces)] = value }
        }
        guard let totalKB = values["MemTotal"], totalKB > 0 else { return nil }
        // 旧内核无 MemAvailable 时回退 MemFree，与 HealthCheckMetrics 行为一致
        let availableKB = values["MemAvailable"] ?? values["MemFree"] ?? 0
        return MemorySnapshot(
            totalKB: totalKB,
            availableKB: availableKB,
            freeKB: values["MemFree"],
            buffersKB: values["Buffers"],
            cachedKB: values["Cached"],
            swapTotalKB: values["SwapTotal"],
            swapFreeKB: values["SwapFree"]
        )
    }

    static func parseNetwork(text: String?) -> NetworkCounters? {
        guard let text, !text.isEmpty else { return nil }
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var parsedAny = false
        for rawLine in text.components(separatedBy: .newlines) {
            // 跳过表头两行（含 "face" / "bytes"）与空行；数据行形如 "  eth0:   1234 ..."
            guard rawLine.contains(":") else { continue }
            if rawLine.lowercased().contains("bytes") || rawLine.lowercased().contains("face") { continue }
            let parts = rawLine.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            // 过滤 lo 回环网卡，避免容器 / 本机流量重复计入
            guard !name.isEmpty, name != "lo" else { continue }
            let fields = parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // rx_bytes 是第 0 个字段，tx_bytes 是第 8 个字段（跳过 packets/errs/drop/fifo/frame/compressed/multicast）
            guard fields.count >= 9, let rxBytes = UInt64(fields[0]), let txBytes = UInt64(fields[8]) else { continue }
            rx &+= rxBytes
            tx &+= txBytes
            parsedAny = true
        }
        // 非 Linux（无 /proc/net/dev）或仅有回环网卡时返回 nil，UI 显示"暂不支持"而非误导性的 0
        return parsedAny ? NetworkCounters(rxBytes: rx, txBytes: tx) : nil
    }

    static func parseDiskIO(text: String?) -> DiskIOCounters? {
        guard let text, !text.isEmpty else { return nil }
        var readSectors: UInt64 = 0
        var writeSectors: UInt64 = 0
        var parsedAny = false
        for rawLine in text.components(separatedBy: .newlines) {
            let fields = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // /proc/diskstats：major minor name reads merged sectors_read ... writes ... sectors_written ...
            guard fields.count >= 12, Int(fields[0]) != nil else { continue }
            let name = fields[2]
            // 过滤 loop* / ram* / dm-* 虚拟设备；仅统计 minor == 0 的整盘，避免分区重复计数
            if name.hasPrefix("loop") || name.hasPrefix("ram") || name.hasPrefix("dm-") { continue }
            guard fields[1] == "0" else { continue }
            readSectors &+= UInt64(fields[5]) ?? 0
            writeSectors &+= UInt64(fields[9]) ?? 0
            parsedAny = true
        }
        return parsedAny ? DiskIOCounters(readSectors: readSectors, writeSectors: writeSectors) : nil
    }

    static let pseudoFilesystems: Set<String> = ["tmpfs", "devtmpfs", "squashfs", "overlay", "shm", "none", "cgroup", "cgroup2", "udev", "sysfs", "proc"]

    static func parseMounts(text: String?) -> [DiskMountItem] {
        guard let text, !text.isEmpty else { return [] }
        var mounts: [DiskMountItem] = []
        var seen: Set<String> = []
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // 表头首列为 Filesystem；挂载点可含空格，取第 6 列起拼接
            guard fields.count >= 6, fields[0] != "Filesystem" else { continue }
            let device = fields[0]
            if pseudoFilesystems.contains(device) { continue }
            guard let sizeKB = Int(fields[1]), sizeKB > 0,
                  let usedKB = Int(fields[2]),
                  let availableKB = Int(fields[3]) else { continue }
            let mountPoint = Array(fields[5...]).joined(separator: " ")
            guard !seen.contains(mountPoint) else { continue }
            seen.insert(mountPoint)
            mounts.append(DiskMountItem(
                device: device, mountPoint: mountPoint,
                sizeKB: sizeKB, usedKB: usedKB, availableKB: availableKB
            ))
        }
        return mounts.sorted { $0.usageRatio > $1.usageRatio }
    }

    /// 统一解析 GNU `ps -eo pid,user,pcpu,pmem,rss,comm[,args ...]` 与 BusyBox 回退输出：
    /// 前 5 列强类型解析，其后全部字段拼接为 command（两种格式天然兼容）。
    /// 表头 / 非数字行自动跳过；返回顺序不做保证，排序由 `sortedProcesses` 完成。
    static func parseProcesses(text: String?) -> [ProcessInfoItem] {
        guard let text, !text.isEmpty else { return [] }
        var processes: [ProcessInfoItem] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let fields = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 6, let pid = Int(fields[0]), pid > 0 else { continue }
            processes.append(ProcessInfoItem(
                pid: pid,
                user: fields[1],
                cpuPercent: Double(fields[2]) ?? 0,
                memPercent: Double(fields[3]) ?? 0,
                rssKB: Int(fields[4]) ?? 0,
                command: fields.dropFirst(5).joined(separator: " ")
            ))
        }
        return processes
    }

    // MARK: 差分计算（防回绕 / 防除零）

    /// CPU 使用率：totalDelta > 0 时 clamp((busyDelta) / totalDelta, 0...1)；计数器倒退或无增量返回 nil。
    static func cpuUsageRatio(previous: CPUTicks, current: CPUTicks) -> Double? {
        let totalDelta = Int64(current.total) - Int64(previous.total)
        guard totalDelta > 0 else { return nil }
        let idleDelta = Int64(current.idlePlusIOWait) - Int64(previous.idlePlusIOWait)
        let busyDelta = totalDelta - idleDelta
        return min(max(Double(busyDelta) / Double(totalDelta), 0), 1)
    }

    /// 网络 RX/TX 速率（B/s）。dt <= 0 或计数器回绕（curr < prev，常见于重连换基线）时对应字段输出 nil。
    static func networkRate(previous: NetworkCounters, current: NetworkCounters, elapsedSeconds dt: Double) -> (rxBytesPerSecond: Double?, txBytesPerSecond: Double?) {
        func rate(prev: UInt64, curr: UInt64) -> Double? {
            guard dt > 0, curr >= prev else { return nil }
            return Double(curr - prev) / dt
        }
        return (rxBytesPerSecond: rate(prev: previous.rxBytes, curr: current.rxBytes),
                txBytesPerSecond: rate(prev: previous.txBytes, curr: current.txBytes))
    }

    /// 磁盘读/写速率（B/s）：扇区差 × 512 / dt，同样做防回绕保护。
    static func diskRate(previous: DiskIOCounters, current: DiskIOCounters, elapsedSeconds dt: Double) -> (readBytesPerSecond: Double?, writeBytesPerSecond: Double?) {
        let scale = Double(DiskIOCounters.sectorSizeBytes)
        func rate(prev: UInt64, curr: UInt64) -> Double? {
            guard dt > 0, curr >= prev else { return nil }
            return Double(curr - prev) * scale / dt
        }
        return (readBytesPerSecond: rate(prev: previous.readSectors, curr: current.readSectors),
                writeBytesPerSecond: rate(prev: previous.writeSectors, curr: current.writeSectors))
    }

    static func sortedProcesses(_ processes: [ProcessInfoItem], by key: ProcessSortKey) -> [ProcessInfoItem] {
        switch key {
        case .cpu: return processes.sorted { $0.cpuPercent > $1.cpuPercent }
        case .memory: return processes.sorted { Double($0.rssKB) > Double($1.rssKB) }
        }
    }

    // MARK: 安全信号命令

    /// 构造受控的 kill 命令：仅接受强类型 Int / ProcessSignal，PID <= 1 硬拦截。
    static func signalCommand(pid: Int, signal: ProcessSignal) throws -> String {
        guard pid > 1 else { throw ServerMonitorError.unsafeProcessIdentifier(pid) }
        return "kill -s \(signal.rawValue) \(pid)"
    }

    // MARK: 格式化

    /// 速率格式化：>= GB/s 一级、MB/s 一级、KB/s 一级，否则 B/s；负数（异常差分）显示占位符。
    static func formatByteRate(bytesPerSecond: Double?) -> String {
        guard let value = bytesPerSecond, value >= 0 else { return "—" }
        let gigabytes = value / 1_073_741_824
        if gigabytes >= 1 { return String(format: "%.1f GB/s", gigabytes) }
        let megabytes = value / 1_048_576
        if megabytes >= 1 { return String(format: "%.1f MB/s", megabytes) }
        let kilobytes = value / 1_024
        if kilobytes >= 1 { return String(format: "%.0f KB/s", kilobytes) }
        return String(format: "%.0f B/s", value)
    }

    /// 容量格式化（内存 / Swap / 磁盘统一入口）：>= GB 一级，否则 MB。
    static func formatByteCount(bytes: Int?) -> String {
        guard let value = bytes, value > 0 else { return "—" }
        let gigabytes = Double(value) / 1_073_741_824
        if gigabytes >= 1 { return String(format: "%.1f GB", gigabytes) }
        return String(format: "%.0f MB", Double(value) / 1_048_576)
    }

    static func formatUptime(seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    static func formatPercent(ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return "\(Int((ratio * 100).rounded()))%"
    }
}
