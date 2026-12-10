import SwiftUI
import SwiftData

/// 健康巡检主面板：单机 / 分组 / 标签一键巡检，并展示最近一次结果。
@MainActor
struct HealthCheckSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \ServerGroup.sortOrder) private var groups: [ServerGroup]
    let servers: [Server]
    let preselectedServerID: UUID?
    var onOpenTerminal: (@MainActor (Server) -> Void)?

    @State private var viewModel: HealthCheckViewModel?
    @State private var detailServer: Server?
    @State private var showRules = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var availableTags: [String] {
        Array(Set(servers.flatMap(\.tags))).sorted()
    }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    content(viewModel)
                } else {
                    ProgressView("Loading...")
                }
            }
            .navigationTitle("Health Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let viewModel {
                        selectionMenu(viewModel)
                        Button {
                            showRules = true
                        } label: {
                            Label("Rules", systemImage: "slider.horizontal.3")
                        }
                    }
                }
            }
            .sheet(item: $detailServer) { server in
                HealthCheckDetailSheet(
                    server: server,
                    result: viewModel?.result(for: server.id),
                    onOpenTerminal: {
                        dismiss()
                        onOpenTerminal?(server)
                    }
                )
            }
            .sheet(isPresented: $showRules) {
                NavigationStack { HealthCheckRuleEditorSheet() }
            }
            .onAppear {
                guard viewModel == nil else { return }
                let model = HealthCheckViewModel(modelContext: modelContext)
                if let preselectedServerID {
                    model.selectedServerIDs = [preselectedServerID]
                } else {
                    model.selectAll(servers)
                }
                viewModel = model
            }
        }
    }

    // MARK: - 主体

    @ViewBuilder
    private func content(_ viewModel: HealthCheckViewModel) -> some View {
        List {
            targetsSection(viewModel)
            actionSection(viewModel)
            if !viewModel.results.isEmpty {
                resultsSection(viewModel)
            }
        }
        .hostKeyConfirmation(
            decision: viewModel.pendingHostKey,
            onTrust: { decision in viewModel.trustHostKey(decision, servers: servers) },
            onReject: { viewModel.rejectHostKey() },
            onDismiss: { viewModel.dismissPendingHostKey() }
        )
        .alert("Error", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func targetsSection(_ viewModel: HealthCheckViewModel) -> some View {
        Section {
            ForEach(servers) { server in
                Button {
                    HapticManager.selection()
                    viewModel.toggle(server)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: viewModel.selectedServerIDs.contains(server.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(viewModel.selectedServerIDs.contains(server.id) ? palette.brandAccent : palette.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).foregroundStyle(palette.primaryText)
                            Text(server.displayAddress)
                                .font(NexusTheme.mono(11))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        if let result = viewModel.result(for: server.id) {
                            statusBadge(result.status)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(viewModel.selectedServerIDs.contains(server.id)
                                    ? String(localized: "Selected")
                                    : String(localized: "Not selected"))
            }
        } header: {
            Text("Target Servers")
        } footer: {
            Text("Checks run at most 5 servers concurrently. Host keys must be trusted before running.")
        }
    }

    private func actionSection(_ viewModel: HealthCheckViewModel) -> some View {
        Section {
            Button {
                HapticManager.impact(.medium)
                viewModel.start(servers: servers)
            } label: {
                HStack {
                    if viewModel.isRunning { ProgressView().scaleEffect(0.85) }
                    Label(
                        viewModel.isRunning ? String(localized: "Checking...") : String(localized: "Run Health Check"),
                        systemImage: "waveform.path.ecg"
                    )
                }
            }
            .disabled(viewModel.isRunning || viewModel.selectedServerIDs.isEmpty)

            if viewModel.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(viewModel.completedCount), total: Double(max(viewModel.totalCount, 1)))
                    Text(String(localized: "Checked \(viewModel.completedCount) of \(viewModel.totalCount)"))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Button(role: .destructive) {
                    viewModel.cancel()
                } label: {
                    Label("Cancel Check", systemImage: "stop.circle")
                }
            }
        }
    }

    private func resultsSection(_ viewModel: HealthCheckViewModel) -> some View {
        Section("Results") {
            ForEach(servers) { server in
                if let result = viewModel.result(for: server.id) {
                    Button {
                        detailServer = server
                    } label: {
                        resultRow(result)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func resultRow(_ result: HealthCheckResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: result.status.symbolName)
                .foregroundStyle(color(for: result.status))
            VStack(alignment: .leading, spacing: 3) {
                Text(result.serverName).font(.headline).foregroundStyle(palette.primaryText)
                if let message = result.errorMessage {
                    Text(message).font(.caption).foregroundStyle(palette.error).lineLimit(2)
                } else {
                    Text(summary(for: result))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
        }
    }

    private func summary(for result: HealthCheckResult) -> String {
        let failed = result.ruleOutcomes.filter { !$0.passed }.count
        let latency = result.latencyMilliseconds.map { "\($0) ms" } ?? "—"
        if failed > 0 {
            return String(localized: "\(failed) rule(s) failed · \(latency)", comment: "Health check summary")
        }
        return String(localized: "\(result.ruleOutcomes.count) rule(s) passed · \(latency)", comment: "Health check summary")
    }

    private func statusBadge(_ status: HealthCheckStatus) -> some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbolName)
            Text(status.displayName)
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color(for: status).opacity(0.14))
        .foregroundStyle(color(for: status))
        .clipShape(Capsule())
    }

    private func color(for status: HealthCheckStatus) -> Color {
        switch status {
        case .healthy: return palette.connected
        case .warning: return palette.connecting
        case .critical: return palette.error
        case .unreachable: return palette.muted
        case .notChecked: return palette.muted
        }
    }

    private func selectionMenu(_ viewModel: HealthCheckViewModel) -> some View {
        Menu {
            Button {
                viewModel.selectAll(servers)
            } label: {
                Label("Select All", systemImage: "checkmark.circle")
            }
            Button {
                viewModel.deselectAll()
            } label: {
                Label("Deselect All", systemImage: "circle")
            }
            if !groups.isEmpty {
                Divider()
                ForEach(groups) { group in
                    Button {
                        viewModel.toggle(group: group, servers: servers)
                    } label: {
                        Label(group.name, systemImage: group.icon)
                    }
                }
                Button {
                    viewModel.toggle(group: nil, servers: servers)
                } label: {
                    Label("Ungrouped", systemImage: "tray")
                }
            }
            if !availableTags.isEmpty {
                Divider()
                ForEach(availableTags, id: \.self) { tag in
                    Button {
                        viewModel.toggle(tag: tag, servers: servers)
                    } label: {
                        Label(tag, systemImage: "tag")
                    }
                }
            }
        } label: {
            Label("Selection", systemImage: "checklist")
        }
    }
}
