import Foundation

// MARK: - 采集原始计数（纯值类型，Sendable，无 UI / 网络依赖）

/// `/proc/stat` 首行 `cpu ` 计数器（单位：时钟 tick），用于相邻采样的 CPU 差分计算。
struct CPUTicks: Sendable, Equatable {
    var user: UInt64 = 0
    var nice: UInt64 = 0
    var system: UInt64 = 0
    var idle: UInt64 = 0
    var iowait: UInt64 = 0
    var irq: UInt64 = 0
    var softirq: UInt64 = 0
    var steal: UInt64 = 0

    /// 总 tick（与 Linux `top` 的 total 定义一致）。
    var total: UInt64 { user &+ nice &+ system &+ idle &+ iowait &+ irq &+ softirq &+ steal }
    /// 空闲 + IO 等待，作为差分计算的减项。
    var idlePlusIOWait: UInt64 { idle &+ iowait }

    private static let fieldNames = ["user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal"]

    /// 解析形如 `cpu  user nice system idle iowait irq softirq steal ...` 的首行。
    /// 旧内核字段不足时按 0 补齐；多出的 guest / guest_nice 等字段直接忽略。
    static func parse(line: String) -> CPUTicks? {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        // 至少需要 "cpu" + user + idle 两个数值才有意义
        guard fields.first == "cpu", fields.count >= 3 else { return nil }

        var values = [UInt64](repeating: 0, count: fieldNames.count)
        for (offset, name) in fieldNames.enumerated() where offset + 1 < fields.count {
            _ = name // 顺序即字段顺序，名称仅作文档用途
            values[offset] = UInt64(fields[offset + 1]) ?? 0
        }
        return CPUTicks(
            user: values[0], nice: values[1], system: values[2], idle: values[3],
            iowait: values[4], irq: values[5], softirq: values[6], steal: values[7]
        )
    }
}

/// `/proc/net/dev` 汇总（已过滤 `lo` 回环网卡）。
struct NetworkCounters: Sendable, Equatable {
    var rxBytes: UInt64 = 0
    var txBytes: UInt64 = 0
}

/// `/proc/diskstats` 物理盘扇区累计。速率换算统一按 512 字节/扇区。
struct DiskIOCounters: Sendable, Equatable {
    static let sectorSizeBytes = 512

    var readSectors: UInt64 = 0
    var writeSectors: UInt64 = 0
}

/// `df -kP` 单分区快照（KB 单位）。
struct DiskMountItem: Sendable, Identifiable, Equatable {
    /// 以挂载点为唯一键（同一快照内挂载点不重复）
    var id: String { mountPoint }
    let device: String
    let mountPoint: String
    let sizeKB: Int
    let usedKB: Int
    let availableKB: Int

    var usageRatio: Double {
        guard sizeKB > 0 else { return 0 }
        return min(max(Double(usedKB) / Double(sizeKB), 0), 1)
    }
}

/// `ps` 行解析出的进程条目。command 为 comm 及之后全部字段的拼接（可能含参数）。
struct ProcessInfoItem: Sendable, Identifiable, Equatable {
    var id: Int { pid }

    let pid: Int
    let user: String
    let cpuPercent: Double
    let memPercent: Double
    /// 常驻内存（KB）
    let rssKB: Int
    let command: String
}

/// `/proc/meminfo` 关键字段子集。available 缺失时回退 MemFree（与 HealthCheckMetrics 一致）。
struct MemorySnapshot: Sendable, Equatable {
    let totalKB: Int
    let availableKB: Int
    let freeKB: Int?
    let buffersKB: Int?
    let cachedKB: Int?
    let swapTotalKB: Int?
    let swapFreeKB: Int?

    var usedKB: Int { max(totalKB - availableKB, 0) }
    var usageRatio: Double {
        guard totalKB > 0 else { return 0 }
        return min(max(Double(usedKB) / Double(totalKB), 0), 1)
    }
    var swapUsedKB: Int? {
        guard let total = swapTotalKB, total > 0, let free = swapFreeKB else { return nil }
        return max(total - free, 0)
    }
}

/// `@@NX_SYS` 段：内核版本与在线核数。hostname 以服务器名称展示，不重复采集。
struct SystemInfo: Sendable, Equatable {
    var kernelRelease: String?
    var cpuCount: Int?
}

/// 单次轮询样本：只存时间戳与原始计数 / 快照，速率一律由 Parser 差分函数派生，
/// 避免计数器基线（重连后失效）混入历史。
struct MonitorSample: Sendable, Identifiable {
    var id: Date { capturedAt }

    let capturedAt: Date
    let system: SystemInfo?
    let cpuTicks: CPUTicks?
    let loadAverage1: Double?
    let loadAverage5: Double?
    let loadAverage15: Double?
    let uptimeSeconds: Int?
    let memory: MemorySnapshot?
    let network: NetworkCounters?
    let diskIO: DiskIOCounters?
    /// df 解析结果（已过滤 tmpfs / devtmpfs / squashfs / overlay 等伪文件系统）
    let mounts: [DiskMountItem]
    /// Top 进程（GNU --sort 与 BusyBox 回退两种格式统一解析，排序交给视图层）
    let processes: [ProcessInfoItem]

    /// /proc 是否可用：决定非 Linux 系统时缺失项显示"暂不支持"而非报错。
    var isLinuxSample: Bool { cpuTicks != nil || memory != nil }
}

// MARK: - 进程信号与安全约束

/// 允许发送的信号集合。rawValue 直接作为 `kill -s NAME` 的参数，受控且固定。
enum ProcessSignal: String, CaseIterable, Identifiable, Sendable {
    /// SIGHUP：重载配置（优雅）
    case hup = "HUP"
    /// SIGTERM：请求终止（优雅）
    case term = "TERM"
    /// SIGKILL：强制结束（破坏性，UI 需 destructive 样式与更醒目的确认）
    case kill = "KILL"

    var id: String { rawValue }

    var signalName: String { "SIG\(rawValue)" }
}

/// 进程排序键。
enum ProcessSortKey: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case memory

    var id: String { rawValue }
}

// MARK: - 刷新周期与连接状态

/// 用户可选采样周期（持久化到 AppDefaults.Keys.monitorRefreshInterval）。
enum MonitorRefreshInterval: Double, CaseIterable, Identifiable, Sendable {
    case oneSecond = 1.0
    case twoSeconds = 2.0
    case fiveSeconds = 5.0

    var id: Double { rawValue }

    /// UI 短标签（纯数字 + 单位，无本地化负担）
    var label: String { "\(Int(rawValue))s" }
}

/// 监控页连接状态机。paused 表示 SSH 仍在线但轮询已挂起。
enum MonitorConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case paused
    /// 携带本地化错误摘要，由主视图展示重试入口
    case failed(String)
}
