import XCTest
@testable import nexus_shell

/// 实时服务器监控的 /proc 解析、差分速率计算、降级与信号安全校验单测。
final class ServerMonitorParserTests: XCTestCase {
    /// df -kP / diskstats / ps 全部使用真实命令会输出的 KB 整数与标准格式
    private let sampleFixture = """
    @@NX_SYS
    Linux 6.5.0-21-generic
    8
    @@NX_STAT
    cpu  20583 0 4072 1394391 137 1562 2 41
    @@NX_LOAD
    0.52 0.48 0.44 1/234 5678
    @@NX_UPTIME
    123456.78 987654.32
    @@NX_MEM
    MemTotal:       16342752 kB
    MemAvailable:   8808912 kB
    MemFree:        2133044 kB
    SwapTotal:       262140 kB
    SwapFree:        262008 kB
    @@NX_NET
    Inter-|   Receive                                                |  Transmit
     face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier
      lo:       0       0    0    0    0     0          0         0        0       0    0    0    0     0       0
    eth0: 123456789    123456    0    0    0     0          0         0  987654321    654321    0    0    0     0       0
    @@NX_DISK_IO
     8       0 loop0        0   0       0       0      0   0       0      0       0       0       0       0       0
     8       1 ram0         5   5       4       1      6   6       5       1       7       7       9       3       0
    259       1 nvme0n1p1   100   0     8000      10     50   0    40000      12       0       0       60       2       0
    259       0 nvme0n1     900   0    72000      10    500   0   400000      12       0       0      600       2       0
    @@NX_DF
    Filesystem      Size  Used Avail Use% Mounted on
    /dev/nvme0n1p3  102564608  63963136  38601472  63% /
    /dev/sda1        60817408  44040192  16777216  73% /mnt/data backup
    tmpfs            16384000         0  16384000   0% /run/user/1000
    overlay         96704512  122066944  130654464 46% /var/lib/docker/overlay2/x/y
    @@NX_PS
        PID USER      PR  %CPU %MEM     RSS COMMAND
       4321 root     -    4.2  1.1  184576 nginx: worker process
         99 postgres -     0.3  0.4   40960 postgres: checkpointer
        777 systemd -     0.0  0.1   12288 (sd-pam)
    """

    // MARK: - /proc 全量解析

    func testParseSampleExtractsAllSections() {
        let sample = ServerMonitorParser.parseSample(sampleFixture, capturedAt: Date())

        XCTAssertEqual(sample.system?.kernelRelease, "Linux 6.5.0-21-generic")
        XCTAssertEqual(sample.system?.cpuCount, 8)

        // cpu 行：user=20583 nice=0 system=4072 idle=1394391 iowait=137 irq=1562 softirq=2 steal=41
        XCTAssertEqual(sample.cpuTicks?.user, 20583)
        XCTAssertEqual(sample.cpuTicks?.system, 4072)
        XCTAssertEqual(sample.cpuTicks?.idlePlusIOWait, 1_394_528)
        XCTAssertEqual(sample.cpuTicks?.steal, 41)

        XCTAssertEqual(sample.loadAverage1, 0.52)
        XCTAssertEqual(sample.loadAverage5, 0.48)
        XCTAssertEqual(sample.loadAverage15, 0.44)
        XCTAssertEqual(sample.uptimeSeconds, 123456)

        XCTAssertEqual(sample.memory?.totalKB, 16_342_752)
        XCTAssertEqual(sample.memory?.availableKB, 8_808_912)
        XCTAssertEqual(sample.memory?.usedKB, 7_533_840)
        XCTAssertEqual(sample.memory?.swapUsedKB, 132)

        // lo 回环与表头不计入；只有 eth0
        XCTAssertEqual(sample.network?.rxBytes, 123_456_789)
        XCTAssertEqual(sample.network?.txBytes, 987_654_321)

        // loop / ram / 分区(nvme0n1p1) 均被排除，只累计整盘 nvme0n1
        XCTAssertEqual(sample.diskIO?.readSectors, 72_000)
        XCTAssertEqual(sample.diskIO?.writeSectors, 400_000)

        // tmpfs / overlay 被过滤；保留含空格的挂载点 "/mnt/data backup"，按使用率降序
        XCTAssertEqual(sample.mounts.count, 2)
        XCTAssertEqual(sample.mounts[0].mountPoint, "/mnt/data backup")
        XCTAssertEqual(sample.mounts[0].usedKB, 44_040_192)
        XCTAssertEqual(sample.mounts[1].mountPoint, "/")

        XCTAssertEqual(sample.processes.count, 3)
        let byPid = Dictionary(uniqueKeysWithValues: sample.processes.map { ($0.pid, $0) })
        XCTAssertEqual(byPid[4321]?.command, "nginx: worker process")
        XCTAssertEqual(byPid[4321]?.cpuPercent, 4.2)
        XCTAssertEqual(byPid[99]?.user, "postgres")
        // PID <= 1 的进程仍可展示，但信号命令层必须拦截（见下方安全测试）
        XCTAssertEqual(byPid[777]?.pid, 777)
    }

    func testDiskstatsFiltersPartitionAndVirtualDevices() {
        // minor != 0 的分区行与 loop / ram 设备必须排除，避免整盘 + 分区重复计数
        let text = """
        259       0 nvme0n1     900   0     72000      10    500   0    400000      12
        259       1 nvme0n1p1   100   0      8000      10     50   0     40000      12
        8         0 loop0         0   0         0       0      0   0         0      12
        """
        let counters = ServerMonitorParser.parseDiskIO(text: text)
        XCTAssertEqual(counters?.readSectors, 72_000)
        XCTAssertEqual(counters?.writeSectors, 400_000)

        // 非 Linux（无 /proc/diskstats 表结构）时返回 nil，而非误导性的 0
        XCTAssertNil(ServerMonitorParser.parseDiskIO(text: "Inter-|   Receive\n face |bytes"))
    }

    func testNetworkSkipsNonLinuxAndLoopOnly() {
        XCTAssertNil(ServerMonitorParser.parseNetwork(nil))
        XCTAssertNil(ServerMonitorParser.parseNetwork("Inter-|   Receive  |  Transmit\n face |bytes ..."))

        // 仅有回环网卡 → nil（UI 显示"暂不支持"，而非误导性的 0 B/s）
        let loopOnly = " Inter-| Receive | Transmit\n  lo:   100   5    0  0  0   0   0   0    200   10    0"
        XCTAssertNil(ServerMonitorParser.parseNetwork(loopOnly))

        // 回环 + wlan0 → 只累计 wlan0
        let mixed = loopOnly + "\n  wlan0: 4096  30  0  0  0  0  0  0  8192  40"
        let counters = ServerMonitorParser.parseNetwork(mixed)
        XCTAssertEqual(counters?.rxBytes, 4_096)
        XCTAssertEqual(counters?.txBytes, 8_192)
    }

    // MARK: - CPU / 网络 / 磁盘差分速率与计数器回绕保护

    func testCpuUsageDelta() {
        let previous = CPUTicks(user: 100, nice: 0, system: 50, idle: 800, iowait: 0, irq: 0, softirq: 0, steal: 0)
        // totalDelta=250，idleDelta=+30 → busy 220/250 = 0.88
        let current = CPUTicks(user: 160, nice: 0, system: 70, idle: 830, iowait: 0, irq: 0, softirq: 0, steal: 0)
        XCTAssertEqual(ServerMonitorParser.cpuUsageRatio(previous: previous, current: current), 0.88)

        // 无增量（首个采样前基线相同）→ nil，不输出 0% 误导值
        let frozen = CPUTicks(user: 10, idle: 90)
        XCTAssertNil(ServerMonitorParser.cpuUsageRatio(previous: frozen, current: frozen))

        // 计数器回绕（curr < prev）→ nil，绝不产生负使用率
        let wrapped = CPUTicks(user: 5, system: 5, idle: 10)
        XCTAssertNil(ServerMonitorParser.cpuUsageRatio(previous: current, current: wrapped))

        // busy > total 的异常输入 clamp 到 1.0
        let skewed = CPUTicks(user: 90, system: 60, idle: 5, iowait: 0)
        XCTAssertEqual(ServerMonitorParser.cpuUsageRatio(previous: previous, current: skewed), 1.0)
    }

    func testCpuTicksParseHandlesShortAndLongLines() {
        // 旧内核缺少 irq / softirq / steal → 按 0 补齐
        let old = CPUTicks.parse(line: "cpu  9768 6 334 10181")
        XCTAssertEqual(old?.idle, 10_181)
        XCTAssertEqual(old?.steal, 0)

        // guest / guest_nice 等额外字段忽略
        let modern = CPUTicks.parse(line: "cpu  20583 0 4072 1394391 137 1562 2 41 0 0")
        XCTAssertEqual(modern?.user, 20_583)
        XCTAssertEqual(modern?.steal, 41)

        XCTAssertNil(CPUTicks.parse(line: "cpu_stat junk"))
        XCTAssertNil(CPUTicks.parse(line: "intr 123"))
    }

    func testNetworkRateAndWrapProtection() {
        let previous = NetworkCounters(rxBytes: 1_000, txBytes: 500)
        let current = NetworkCounters(rxBytes: 3_000, txBytes: 1_500)

        let rate = ServerMonitorParser.networkRate(previous: previous, current: current, elapsedSeconds: 2.0)
        XCTAssertEqual(rate.rxBytesPerSecond, 1_000) // (3000-1000)/2
        XCTAssertEqual(rate.txBytesPerSecond, 500)

        // dt <= 0 → nil，绝不输出 inf / NaN
        XCTAssertNil(ServerMonitorParser.networkRate(previous: previous, current: current, elapsedSeconds: 0).rxBytesPerSecond)
        XCTAssertNil(ServerMonitorParser.networkRate(previous: current, current: previous, elapsedSeconds: 1.5).txBytesPerSecond)

        // 单侧回绕：另一侧仍可用（rx 正常、tx 计数器重置）
        let partialWrap = NetworkCounters(rxBytes: 3_000, txBytes: 10)
        let mixed = ServerMonitorParser.networkRate(previous: previous, current: partialWrap, elapsedSeconds: 1.0)
        XCTAssertEqual(mixed.rxBytesPerSecond, 2_000)
        XCTAssertNil(mixed.txBytesPerSecond)
    }

    func testDiskRateScalingAndWrapProtection() {
        let previous = DiskIOCounters(readSectors: 100, writeSectors: 50)
        let current = DiskIOCounters(readSectors: 300, writeSectors: 450)

        let rate = ServerMonitorParser.diskRate(previous: previous, current: current, elapsedSeconds: 2.0)
        XCTAssertEqual(rate.readBytesPerSecond, (200 * 512) / 2) // 51_200 B/s
        XCTAssertEqual(rate.writeBytesPerSecond, (400 * 512) / 2) // 102_400 B/s

        // 回绕 → nil；dt = 0 → nil
        XCTAssertNil(ServerMonitorParser.diskRate(previous: current, current: previous, elapsedSeconds: 1).writeBytesPerSecond)
        XCTAssertNil(ServerMonitorParser.diskRate(previous: previous, current: current, elapsedSeconds: 0).readBytesPerSecond)

        XCTAssertEqual(ServerMonitorParser.formatByteRate(bytesPerSecond: nil), "—")
        XCTAssertEqual(ServerMonitorParser.formatByteRate(bytesPerSecond: -1), "—")
    }

    // MARK: - BusyBox / 非 Linux 降级

    func testProcessParsingSupportsGnuAndBusyBoxFormats() {
        // GNU：pid user pcpu pmem rss comm args（args 含空格 → command 为 comm+参数拼接）
        let gnu = """
            PID USER      PR  %CPU %MEM     RSS COMMAND
           4321 root     -    4.2  1.1  184576 nginx: worker process
        """
        let gnuProcesses = ServerMonitorParser.parseProcesses(text: gnu)
        XCTAssertEqual(gnuProcesses.count, 1)
        XCTAssertEqual(gnuProcesses[0].command, "nginx: worker process")

        // BusyBox 回退：pid user cpu mem rss command（无 --sort / PR 列），6 列统一解析
        let busyboxOutput = """
            PID USER %CPU %MEM RSS COMMAND
           4321 root 0.0  0.1   512 sshd -b
        """
        let busyboxProcesses = ServerMonitorParser.parseProcesses(text: busyboxOutput)
        XCTAssertEqual(busyboxProcesses.count, 1)
        XCTAssertEqual(busyboxProcesses[0].command, "sshd -b")
        XCTAssertEqual(busyboxProcesses[0].rssKB, 512)

        // 非 Linux（ps / proc 均无输出）→ parseSample 返回空结果而非崩溃或误读噪音
        let darwinSample = ServerMonitorParser.parseSample("""
        @@NX_SYS
        Darwin 23.6.0
        """, capturedAt: Date())
        XCTAssertTrue(darwinSample.processes.isEmpty)
        XCTAssertNil(darwinSample.cpuTicks)
        XCTAssertTrue(darwinSample.mounts.isEmpty)
        XCTAssertTrue(ServerMonitorParser.parseProcesses(text: nil).isEmpty)
    }

    func testProcessesSortingBySelectedKey() {
        let processes = [
            ProcessInfoItem(pid: 10, user: "a", cpuPercent: 1.5, memPercent: 2.0, rssKB: 30_000, command: "low"),
            ProcessInfoItem(pid: 20, user: "b", cpuPercent: 42.0, memPercent: 0.5, rssKB: 100_000, command: "hot-cpu"),
            ProcessInfoItem(pid: 30, user: "c", cpuPercent: 2.0, memPercent: 9.0, rssKB: 900_000, command: "fat-mem")
        ]
        let byCpu = ServerMonitorParser.sortedProcesses(processes, by: .cpu)
        XCTAssertEqual(byCpu.map(\.pid), [20, 30, 10])

        let byMemory = ServerMonitorParser.sortedProcesses(processes, by: .memory)
        XCTAssertEqual(byMemory.map(\.pid), [30, 20, 10])
    }

    // MARK: - 挂载点过滤（伪文件系统与重复挂载）

    func testMountFiltering() {
        let text = """
        Filesystem      Size  Used Avail Use% Mounted on
        tmpfs            79872     0   79872   0% /dev/shm
        devtmpfs       16384000     0  16384000   0% /dev
        overlay         96704512  122066944  130654464 46% /var/lib/docker
        none              1     1     0  100% /nonexistent
        """
        XCTAssertEqual(ServerMonitorParser.parseMounts(text: text).count, 0)

        // 真实分区保留，含空格挂载点完整解析
        let real = """
        Filesystem      Size  Used Avail Use% Mounted on
        /dev/mmcblk0p1   59680000  41943040  17737000  71% /root storage
        """
        let mounts = ServerMonitorParser.parseMounts(text: real)
        XCTAssertEqual(mounts.count, 1)
        XCTAssertEqual(mounts[0].device, "/dev/mmcblk0p1")
        XCTAssertEqual(mounts[0].mountPoint, "/root storage")

        // >95% 阈值语义由 UI 消费（warning/connecting、error），这里校验解析出的比例精确
        let high = """
        Filesystem      Size  Used Avail Use% Mounted on
        /dev/sdb1      104857600  100663296   4194304  96% /backup
        """
        XCTAssertEqual(ServerMonitorParser.parseMounts(text: high).first?.usageRatio ?? -1, 0.96)

        // Size = 0 的异常行跳过，避免除零；挂载点重复时保留首条
        let weird = """
        Filesystem      Size  Used Avail Use% Mounted on
        /dev/sdc1             0         0         0   0% /dupe
        /dev/sdc1             0         0         0   0% /dupe
        """
        XCTAssertEqual(ServerMonitorParser.parseMounts(text: weird).count, 0)
    }

    // MARK: - 信号命令安全校验（PID <= 1 拦截与注入免疫）

    func testSignalCommandBlocksDangerousPids() {
        let dangerous = [0, 1, -1, -99]
        for pid in dangerous {
            XCTAssertThrowsError(try ServerMonitorParser.signalCommand(pid: pid, signal: .term)) { error in
                guard case ServerMonitorError.unsafeProcessIdentifier(let rejected) = error else {
                    return XCTFail("expected unsafeProcessIdentifier, got \(error)")
                }
                XCTAssertEqual(rejected, pid)
            }
        }
    }

    func testSignalCommandFormatIsFixedAndInjectionImmune() {
        // 固定格式 kill -s <NAME> <pid>：只含受控 token，绝无 shell 元字符注入空间
        XCTAssertEqual(try ServerMonitorParser.signalCommand(pid: 4321, signal: .term), "kill -s TERM 4321")
        XCTAssertEqual(try ServerMonitorParser.signalCommand(pid: 7, signal: .hup), "kill -s HUP 7")
        XCTAssertEqual(try ServerMonitorParser.signalCommand(pid: 99, signal: .kill), "kill -s KILL 99")

        for signal in ProcessSignal.allCases {
            let command = (try? ServerMonitorParser.signalCommand(pid: 1234, signal: signal)) ?? ""
            XCTAssertFalse(command.isEmpty)
            let tokens = command.split(whereSeparator: { $0 == " " || $0 == "\t" })
            XCTAssertEqual(tokens.count, 4)
            XCTAssertEqual(tokens[0], "kill")
            XCTAssertEqual(tokens[1], "-s")
            XCTAssertTrue(tokens[2].allSatisfy { $0.isLetter })
            XCTAssertTrue(tokens[3].allSatisfy { $0.isNumber })
        }
    }

    // MARK: - 内存降级与格式化

    func testMemoryFallbackAndFormatting() {
        let noAvailable = """
        MemTotal:       16342752 kB
        MemFree:         8308912 kB
        SwapTotal:            0 kB
        SwapFree:            0 kB
        """.split(separator: "\n").map(String.init)
        let snapshot = ServerMonitorParser.parseMemory(lines: noAvailable)
        XCTAssertEqual(snapshot?.availableKB, 8_308_912) // 回退 MemFree
        XCTAssertEqual(snapshot?.usedKB, 8_033_840)
        XCTAssertNil(snapshot?.swapUsedKB) // SwapTotal = 0 → 无 swap

        // 缺少 MemTotal（非 Linux / BusyBox 异常输出）→ nil
        XCTAssertNil(ServerMonitorParser.parseMemory(lines: ["MemFree: 100 kB"]))

        XCTAssertEqual(ServerMonitorParser.formatByteRate(bytesPerSecond: 2 * 1_073_741_824), "2.0 GB/s")
        XCTAssertEqual(ServerMonitorParser.formatByteRate(bytesPerSecond: 512.0), "512 B/s")
        XCTAssertEqual(ServerMonitorParser.formatByteCount(bytes: 8_808_912 * 1_024), "8.4 GB")
    }

    func testSectionSplitterIgnoresNoise() {
        let sections = ServerMonitorParser.splitSections("""
        @@NX_UPTIME
        ssh: could not resolve banner
        123.45 67.89
        """)
        XCTAssertEqual(sections["@@NX_UPTIME"]?.count, 2)
        // 首行非数字 → uptime 解析为 nil（防御脏输出）
        XCTAssertNil(ServerMonitorParser.parseUptimeSeconds(lines: sections["@@NX_UPTIME"] ?? []))
    }
}
