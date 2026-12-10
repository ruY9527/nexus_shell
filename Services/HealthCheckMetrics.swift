import Foundation

/// 基础指标快照（纯值类型，便于单测）。
struct SystemMetricsSnapshot: Sendable, Equatable {
    var cpuCount: Int?
    var loadAverage1: Double?
    var loadAverage5: Double?
    var loadAverage15: Double?
    var memoryTotalKB: Int?
    var memoryAvailableKB: Int?
    var rootDiskUsedKB: Int?
    var rootDiskTotalKB: Int?
    var uptimeSeconds: Int?
}

/// 内置基础指标采集与解析。所有方法均为纯函数，便于单元测试。
enum HealthCheckMetrics {
    static let markerLoadAverage = "@@NX_LOADAVG"
    static let markerUptime = "@@NX_UPTIME"
    static let markerMemory = "@@NX_MEMINFO"
    static let markerDisk = "@@NX_DISK"
    static let markerCPUCount = "@@NX_NPROC"

    /// 单次采集命令：只读取 /proc 与 df，不写入任何文件，不改动系统状态。
    static let snapshotCommand = """
    echo "\(markerLoadAverage)"; cat /proc/loadavg 2>/dev/null
    echo "\(markerUptime)"; cat /proc/uptime 2>/dev/null
    echo "\(markerMemory)"; grep -E '^(MemTotal|MemAvailable|MemFree):' /proc/meminfo 2>/dev/null
    echo "\(markerDisk)"; df -kP / 2>/dev/null | tail -n 1
    echo "\(markerCPUCount)"; getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null
    """

    // MARK: - 阈值

    static let warningLoadRatio = 0.7
    static let criticalLoadRatio = 1.0
    static let warningUsageRatio = 0.85
    static let criticalUsageRatio = 0.95
    static let warningLatencyMilliseconds = 800
    static let criticalLatencyMilliseconds = 2000

    // MARK: - 解析

    static func parseSnapshot(_ output: String) -> SystemMetricsSnapshot {
        var snapshot = SystemMetricsSnapshot()
        var section = ""

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("@@NX_") {
                section = line
                continue
            }

            switch section {
            case markerLoadAverage:
                let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard fields.count >= 3 else { continue }
                snapshot.loadAverage1 = Double(fields[0])
                snapshot.loadAverage5 = Double(fields[1])
                snapshot.loadAverage15 = Double(fields[2])
            case markerUptime:
                let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard let first = fields.first, let seconds = Double(first) else { continue }
                snapshot.uptimeSeconds = Int(seconds)
            case markerMemory:
                let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let digits = parts[1].trimmingCharacters(in: .whitespaces)
                    .split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
                guard let value = Int(digits) else { continue }
                switch key {
                case "MemTotal": snapshot.memoryTotalKB = value
                case "MemAvailable": snapshot.memoryAvailableKB = value
                case "MemFree":
                    // 缺少 MemAvailable 的旧内核回退到 MemFree
                    if snapshot.memoryAvailableKB == nil { snapshot.memoryAvailableKB = value }
                default: break
                }
            case markerDisk:
                let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard fields.count >= 3 else { continue }
                snapshot.rootDiskTotalKB = Int(fields[1])
                snapshot.rootDiskUsedKB = Int(fields[2])
            case markerCPUCount:
                snapshot.cpuCount = Int(line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? "")
            default:
                continue
            }
        }
        return snapshot
    }

    // MARK: - 指标构建

    static func buildMetrics(snapshot: SystemMetricsSnapshot, latencyMilliseconds: Int) -> [HealthCheckMetric] {
        var metrics: [HealthCheckMetric] = []

        metrics.append(HealthCheckMetric(
            id: "latency",
            title: String(localized: "Latency", comment: "Health metric title"),
            value: "\(latencyMilliseconds) ms",
            ratio: nil,
            severity: latencySeverity(milliseconds: latencyMilliseconds)
        ))

        if let load = snapshot.loadAverage1 {
            let cores = max(snapshot.cpuCount ?? 1, 1)
            let ratio = load / Double(cores)
            let display = String(format: "%.2f / %d", load, cores)
            metrics.append(HealthCheckMetric(
                id: "cpu",
                title: String(localized: "CPU Load (1m)", comment: "Health metric title"),
                value: display,
                ratio: min(max(ratio, 0), 1.5),
                severity: usageSeverity(ratio: ratio, warning: warningLoadRatio, critical: criticalLoadRatio)
            ))
        }

        if let total = snapshot.memoryTotalKB, total > 0,
           let available = snapshot.memoryAvailableKB {
            let used = max(total - available, 0)
            let ratio = Double(used) / Double(total)
            metrics.append(HealthCheckMetric(
                id: "memory",
                title: String(localized: "Memory", comment: "Health metric title"),
                value: "\(percentText(ratio)) (\(formatKB(used)) / \(formatKB(total)))",
                ratio: ratio,
                severity: usageSeverity(ratio: ratio, warning: warningUsageRatio, critical: criticalUsageRatio)
            ))
        }

        if let total = snapshot.rootDiskTotalKB, total > 0,
           let used = snapshot.rootDiskUsedKB {
            let ratio = Double(used) / Double(total)
            metrics.append(HealthCheckMetric(
                id: "disk",
                title: String(localized: "Root Disk", comment: "Health metric title"),
                value: "\(percentText(ratio)) (\(formatKB(used)) / \(formatKB(total)))",
                ratio: ratio,
                severity: usageSeverity(ratio: ratio, warning: warningUsageRatio, critical: criticalUsageRatio)
            ))
        }

        if let seconds = snapshot.uptimeSeconds {
            metrics.append(HealthCheckMetric(
                id: "uptime",
                title: String(localized: "Uptime", comment: "Health metric title"),
                value: formatUptime(seconds: seconds),
                ratio: nil,
                severity: .ok
            ))
        }

        return metrics
    }

    // MARK: - 格式化

    static func percentText(_ ratio: Double) -> String {
        "\(Int((ratio * 100).rounded()))%"
    }

    static func formatKB(_ kilobytes: Int) -> String {
        let gigabytes = Double(kilobytes) / 1_048_576
        if gigabytes >= 1 {
            return String(format: "%.1f GB", gigabytes)
        }
        let megabytes = Double(kilobytes) / 1024
        return String(format: "%.0f MB", megabytes)
    }

    static func formatUptime(seconds: Int) -> String {
        guard seconds > 0 else { return "—" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    static func usageSeverity(ratio: Double, warning: Double, critical: Double) -> HealthCheckSeverity {
        if ratio >= critical { return .critical }
        if ratio >= warning { return .warning }
        return .ok
    }

    static func latencySeverity(milliseconds: Int) -> HealthCheckSeverity {
        if milliseconds >= criticalLatencyMilliseconds { return .critical }
        if milliseconds >= warningLatencyMilliseconds { return .warning }
        return .ok
    }
}
