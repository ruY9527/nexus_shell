import SwiftUI

/// 健康检查详情抽屉：指标、自定义规则原始输出与「进入终端排查」入口。
@MainActor
struct HealthCheckDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let server: Server
    let result: HealthCheckResult?
    var onOpenTerminal: (@MainActor () -> Void)?

    @State private var expandedRuleIDs: Set<UUID> = []

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                if let result {
                    if !result.metrics.isEmpty {
                        metricsSection(result)
                    }
                    if !result.ruleOutcomes.isEmpty {
                        rulesSection(result)
                    }
                    if let message = result.errorMessage {
                        Section("Diagnostics") {
                            Text(message)
                                .font(NexusTheme.mono(11))
                                .foregroundStyle(palette.error)
                                .textSelection(.enabled)
                        }
                    }
                } else {
                    Section {
                        Text("No health check has run for this server yet.")
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .navigationTitle("Health Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        dismiss()
                        onOpenTerminal?()
                    } label: {
                        Label("Open Terminal", systemImage: "terminal")
                    }
                }
            }
        }
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: (result?.status ?? .notChecked).symbolName)
                    .font(.title2)
                    .foregroundStyle(color(for: result?.status ?? .notChecked))
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.name).font(.headline)
                    Text(server.displayAddress)
                        .font(NexusTheme.mono(11))
                        .foregroundStyle(palette.secondaryText)
                    if let result {
                        Text(result.checkedAt.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                }
                Spacer()
            }
        }
    }

    private func metricsSection(_ result: HealthCheckResult) -> some View {
        Section("Metrics") {
            ForEach(result.metrics) { metric in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(metric.title).font(.subheadline)
                        Spacer()
                        Text(metric.value)
                            .font(NexusTheme.mono(12))
                            .foregroundStyle(color(for: metric.severity))
                    }
                    if let ratio = metric.ratio {
                        ProgressView(value: min(max(ratio, 0), 1))
                            .tint(color(for: metric.severity))
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func rulesSection(_ result: HealthCheckResult) -> some View {
        Section {
            ForEach(result.ruleOutcomes) { outcome in
                ruleRow(outcome)
            }
        } header: {
            Text("Custom Rules")
        } footer: {
            Text("Raw output is captured from the last check and never includes stored credentials.")
        }
    }

    private func ruleRow(_ outcome: HealthCheckRuleOutcome) -> some View {
        let expanded = expandedRuleIDs.contains(outcome.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if expanded { expandedRuleIDs.remove(outcome.id) } else { expandedRuleIDs.insert(outcome.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: outcome.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(outcome.passed ? palette.connected : palette.error)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outcome.name).font(.subheadline).foregroundStyle(palette.primaryText)
                        Text(outcome.detail).font(.caption).foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    Text(outcome.duration, format: .number.precision(.fractionLength(2)))
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(outcome.command)
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.brandAccent)
                    .textSelection(.enabled)
                Text(outcome.output.isEmpty ? String(localized: "No output") : outcome.output)
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surfaceCanvas)
                    .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.button))
            }
        }
        .padding(.vertical, 2)
    }

    private func color(for status: HealthCheckStatus) -> Color {
        switch status {
        case .healthy: return palette.connected
        case .warning: return palette.connecting
        case .critical: return palette.error
        default: return palette.muted
        }
    }

    private func color(for severity: HealthCheckSeverity) -> Color {
        switch severity {
        case .ok: return palette.connected
        case .warning: return palette.connecting
        case .critical: return palette.error
        }
    }
}
