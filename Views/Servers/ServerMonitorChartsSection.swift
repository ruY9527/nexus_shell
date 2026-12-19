import SwiftUI
import Charts

/// 实时资源监控指标卡片与 Swift Charts 趋势图网格。
@MainActor
struct ServerMonitorChartsSection: View {
    let viewModel: ServerMonitorViewModel
    let palette: NexusTheme.Palette
    let isWideLayout: Bool

    private var columns: [GridItem] {
        if isWideLayout {
            return [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        }
        return [GridItem(.flexible())]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: columns, spacing: 12) {
                cpuCard
                memoryCard
                networkCard
                diskIOCard
            }
            if let mounts = viewModel.latestSample?.mounts, !mounts.isEmpty {
                diskMountsCard(mounts: mounts)
            }
        }
    }

    // MARK: - CPU

    private var cpuCard: some View {
        let latest = viewModel.latestSample
        let cpuRatio = viewModel.latestPoint?.cpuPercent.map { $0 / 100.0 }
        let loadText: String = {
            guard let l1 = latest?.loadAverage1, let l5 = latest?.loadAverage5, let l15 = latest?.loadAverage15 else {
                return "—"
            }
            return String(format: "%.2f / %.2f / %.2f", l1, l5, l15)
        }()

        return cardContainer(title: String(localized: "CPU", comment: "Monitor CPU card"), icon: "cpu", accent: palette.brandAccent) {
            HStack(alignment: .firstTextBaseline) {
                Text(ServerMonitorParser.formatPercent(ratio: cpuRatio))
                    .font(NexusTheme.mono(24, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let cores = latest?.system?.cpuCount {
                    Text(String(localized: "\(cores) cores", comment: "CPU core count"))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            Chart(viewModel.chartPoints) { point in
                if let value = point.cpuPercent {
                    AreaMark(x: .value("Time", point.timestamp), y: .value("CPU", value))
                        .foregroundStyle(palette.brandAccent.opacity(0.18))
                    LineMark(x: .value("Time", point.timestamp), y: .value("CPU", value))
                        .foregroundStyle(palette.brandAccent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(palette.borderSubtle)
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)%").font(.caption2).foregroundStyle(palette.muted)
                        }
                    }
                }
            }
            .frame(height: 88)
            .overlay {
                if latest?.cpuTicks == nil && latest != nil {
                    unsupportedLabel
                }
            }

            Text(String(localized: "Load \(loadText)", comment: "Load average"))
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.secondaryText)
        }
    }

    // MARK: - Memory & Swap

    private var memoryCard: some View {
        let memory = viewModel.latestSample?.memory
        let usedBytes = memory.map { $0.usedKB * 1024 }
        let totalBytes = memory.map { $0.totalKB * 1024 }

        return cardContainer(title: String(localized: "Memory", comment: "Monitor memory card"), icon: "memorychip", accent: palette.connected) {
            HStack(alignment: .firstTextBaseline) {
                Text(ServerMonitorParser.formatPercent(ratio: memory?.usageRatio))
                    .font(NexusTheme.mono(24, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text("\(ServerMonitorParser.formatByteCount(bytes: usedBytes)) / \(ServerMonitorParser.formatByteCount(bytes: totalBytes))")
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.secondaryText)
            }

            Chart(viewModel.chartPoints) { point in
                if let value = point.memoryPercent {
                    AreaMark(x: .value("Time", point.timestamp), y: .value("Memory", value))
                        .foregroundStyle(palette.connected.opacity(0.18))
                    LineMark(x: .value("Time", point.timestamp), y: .value("Memory", value))
                        .foregroundStyle(palette.connected)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(palette.borderSubtle)
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)%").font(.caption2).foregroundStyle(palette.muted)
                        }
                    }
                }
            }
            .frame(height: 88)
            .overlay {
                if memory == nil && viewModel.latestSample != nil {
                    unsupportedLabel
                }
            }

            if let swapTotal = memory?.swapTotalKB, swapTotal > 0, let swapUsed = memory?.swapUsedKB {
                let ratio = min(max(Double(swapUsed) / Double(swapTotal), 0), 1)
                HStack(spacing: 8) {
                    Text(String(localized: "Swap", comment: "Swap label"))
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    ProgressView(value: ratio)
                        .tint(ratio > 0.85 ? palette.connecting : palette.brandAccent)
                    Text("\(ServerMonitorParser.formatByteCount(bytes: swapUsed * 1024))")
                        .font(NexusTheme.mono(10))
                        .foregroundStyle(palette.muted)
                }
            }
        }
    }

    // MARK: - Network

    private var networkCard: some View {
        let rx = viewModel.latestPoint?.netRxBytesPerSecond
        let tx = viewModel.latestPoint?.netTxBytesPerSecond

        return cardContainer(title: String(localized: "Network", comment: "Monitor network card"), icon: "network", accent: palette.brand) {
            HStack(spacing: 14) {
                Label(ServerMonitorParser.formatByteRate(bytesPerSecond: rx), systemImage: "arrow.down")
                    .font(NexusTheme.mono(13, weight: .semibold))
                    .foregroundStyle(palette.connected)
                Label(ServerMonitorParser.formatByteRate(bytesPerSecond: tx), systemImage: "arrow.up")
                    .font(NexusTheme.mono(13, weight: .semibold))
                    .foregroundStyle(palette.brandAccent)
                Spacer()
            }

            Chart(viewModel.chartPoints) { point in
                if let rx = point.netRxBytesPerSecond {
                    LineMark(x: .value("Time", point.timestamp), y: .value("KB/s", rx / 1024.0), series: .value("Series", "RX"))
                        .foregroundStyle(palette.connected)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let tx = point.netTxBytesPerSecond {
                    LineMark(x: .value("Time", point.timestamp), y: .value("KB/s", tx / 1024.0), series: .value("Series", "TX"))
                        .foregroundStyle(palette.brandAccent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(palette.borderSubtle)
                    AxisValueLabel().font(.caption2).foregroundStyle(palette.muted)
                }
            }
            .frame(height: 88)
            .overlay {
                if viewModel.latestSample?.network == nil && viewModel.latestSample != nil {
                    unsupportedLabel
                }
            }
        }
    }

    // MARK: - Disk IO

    private var diskIOCard: some View {
        let readRate = viewModel.latestPoint?.diskReadBytesPerSecond
        let writeRate = viewModel.latestPoint?.diskWriteBytesPerSecond

        return cardContainer(title: String(localized: "Disk I/O", comment: "Monitor disk IO card"), icon: "internaldrive", accent: palette.connecting) {
            HStack(spacing: 14) {
                Label(ServerMonitorParser.formatByteRate(bytesPerSecond: readRate), systemImage: "arrow.down.doc")
                    .font(NexusTheme.mono(13, weight: .semibold))
                    .foregroundStyle(palette.connecting)
                Label(ServerMonitorParser.formatByteRate(bytesPerSecond: writeRate), systemImage: "arrow.up.doc")
                    .font(NexusTheme.mono(13, weight: .semibold))
                    .foregroundStyle(palette.error)
                Spacer()
            }

            Chart(viewModel.chartPoints) { point in
                if let read = point.diskReadBytesPerSecond {
                    LineMark(x: .value("Time", point.timestamp), y: .value("KB/s", read / 1024.0), series: .value("Series", "Read"))
                        .foregroundStyle(palette.connecting)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let write = point.diskWriteBytesPerSecond {
                    LineMark(x: .value("Time", point.timestamp), y: .value("KB/s", write / 1024.0), series: .value("Series", "Write"))
                        .foregroundStyle(palette.error)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(palette.borderSubtle)
                    AxisValueLabel().font(.caption2).foregroundStyle(palette.muted)
                }
            }
            .frame(height: 88)
            .overlay {
                if viewModel.latestSample?.diskIO == nil && viewModel.latestSample != nil {
                    unsupportedLabel
                }
            }
        }
    }

    // MARK: - Mounts

    private func diskMountsCard(mounts: [DiskMountItem]) -> some View {
        cardContainer(title: String(localized: "Disk Partitions", comment: "Monitor disk partitions card"), icon: "externaldrive.connected.to.line.below", accent: palette.secondaryText) {
            VStack(spacing: 10) {
                ForEach(mounts) { mount in
                    let barColor: Color = mount.usageRatio >= 0.95 ? palette.error : (mount.usageRatio >= 0.85 ? palette.connecting : palette.brandAccent)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(mount.mountPoint)
                                .font(NexusTheme.mono(12, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Spacer()
                            Text("\(ServerMonitorParser.formatByteCount(bytes: mount.usedKB * 1024)) / \(ServerMonitorParser.formatByteCount(bytes: mount.sizeKB * 1024)) (\(ServerMonitorParser.formatPercent(ratio: mount.usageRatio)))")
                                .font(NexusTheme.mono(11))
                                .foregroundStyle(barColor == palette.brandAccent ? palette.secondaryText : barColor)
                        }
                        ProgressView(value: mount.usageRatio)
                            .tint(barColor)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var unsupportedLabel: some View {
        Text(String(localized: "Unavailable", comment: "Metric unavailable on non-Linux"))
            .font(.caption)
            .foregroundStyle(palette.muted)
    }

    private func cardContainer<Content: View>(title: String, icon: String, accent: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
        }
    }
}
