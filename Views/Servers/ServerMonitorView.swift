import SwiftUI
import SwiftData

/// 实时服务器资源监控仪表盘主视图。
@MainActor
struct ServerMonitorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var viewModel: ServerMonitorViewModel
    let onOpenTerminal: (() -> Void)?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    init(server: Server, onOpenTerminal: (() -> Void)? = nil) {
        _viewModel = State(initialValue: ServerMonitorViewModel(server: server))
        self.onOpenTerminal = onOpenTerminal
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    statusStrip

                    if let feedback = viewModel.actionFeedback {
                        bannerView(text: feedback, tint: palette.connectedTint, foreground: palette.connected) {
                            viewModel.actionFeedback = nil
                        }
                    }

                    if case .failed(let message) = viewModel.connectionState {
                        failureBanner(message: message)
                    }

                    if viewModel.latestSample == nil {
                        emptyOrLoadingView
                    } else {
                        ServerMonitorChartsSection(
                            viewModel: viewModel,
                            palette: palette,
                            isWideLayout: horizontalSizeClass == .regular
                        )
                        ServerMonitorProcessSection(viewModel: viewModel, palette: palette)
                    }
                }
                .padding(16)
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle(viewModel.server.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Done", comment: "Done button")) {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        ForEach(MonitorRefreshInterval.allCases) { interval in
                            Button {
                                viewModel.setRefreshInterval(interval)
                            } label: {
                                if viewModel.refreshInterval == interval {
                                    Label(interval.label, systemImage: "checkmark")
                                } else {
                                    Text(interval.label)
                                }
                            }
                        }
                    } label: {
                        Text(viewModel.refreshInterval.label)
                            .font(NexusTheme.mono(13, weight: .semibold))
                    }
                    .accessibilityLabel(String(localized: "Refresh Interval", comment: "Monitor refresh interval"))

                    Button {
                        viewModel.togglePause()
                    } label: {
                        Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                    }
                    .accessibilityLabel(viewModel.isPaused ? String(localized: "Resume", comment: "Resume monitoring") : String(localized: "Pause", comment: "Pause monitoring"))

                    if let onOpenTerminal {
                        Button {
                            dismiss()
                            onOpenTerminal()
                        } label: {
                            Image(systemName: "terminal")
                        }
                        .accessibilityLabel(String(localized: "Open Terminal", comment: "Open terminal from monitor"))
                    }
                }
            }
            .hostKeyConfirmation(
                decision: viewModel.pendingHostKey,
                onTrust: { decision in Task { await viewModel.trustHostKeyAndReconnect(decision) } },
                onReject: { viewModel.rejectHostKey() },
                onDismiss: { viewModel.pendingHostKey = nil }
            )
            .alert(
                String(localized: "Error", comment: "Error title"),
                isPresented: Binding(
                    get: { viewModel.actionError != nil },
                    set: { if !$0 { viewModel.actionError = nil } }
                )
            ) {
                Button(String(localized: "OK", comment: "OK button")) { viewModel.actionError = nil }
            } message: {
                Text(viewModel.actionError ?? "")
            }
            .onAppear {
                viewModel.configure(modelContext: modelContext)
                Task { await viewModel.start() }
            }
            .onDisappear {
                viewModel.stop()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    viewModel.handleSceneActive()
                } else {
                    viewModel.handleSceneInactive()
                }
            }
        }
    }

    // MARK: - Subviews

    private var statusStrip: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(stateColor)
                .frame(width: 8, height: 8)
            Text(stateLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Text(viewModel.server.displayAddress)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)

            Spacer()

            if let rtt = viewModel.lastLatencyMs {
                Text("\(rtt) ms")
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.muted)
            }
            if let uptime = viewModel.latestSample?.uptimeSeconds {
                Text(ServerMonitorParser.formatUptime(seconds: uptime))
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.card)
        .clipShape(Capsule())
        .overlay {
            Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.5)
        }
    }

    private var emptyOrLoadingView: some View {
        VStack(spacing: 12) {
            if case .connecting = viewModel.connectionState {
                ProgressView()
                Text(String(localized: "Connecting to monitor stream...", comment: "Monitor connecting message"))
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else if case .failed = viewModel.connectionState {
                EmptyView()
            } else {
                ContentUnavailableView(
                    String(localized: "Waiting for Metrics", comment: "Monitor waiting title"),
                    systemImage: "gauge.with.dots.needle.67percent",
                    description: Text(String(localized: "Live metrics will appear after the first sample completes.", comment: "Monitor waiting description"))
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func failureBanner(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.error)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .lineLimit(3)
            Spacer()
            Button(String(localized: "Retry", comment: "Retry button")) {
                Task { await viewModel.retry() }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(palette.errorTint)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func bannerView(text: String, tint: Color, foreground: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(foreground)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(foreground)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(tint)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var stateColor: Color {
        switch viewModel.connectionState {
        case .connected: return palette.connected
        case .connecting, .paused: return palette.connecting
        case .failed: return palette.error
        case .disconnected: return palette.muted
        }
    }

    private var stateLabel: String {
        switch viewModel.connectionState {
        case .connected: return String(localized: "Live", comment: "Monitor live state")
        case .connecting: return String(localized: "Connecting", comment: "Monitor connecting state")
        case .paused: return String(localized: "Paused", comment: "Monitor paused state")
        case .failed: return String(localized: "Error", comment: "Error title")
        case .disconnected: return String(localized: "Disconnected", comment: "Monitor disconnected state")
        }
    }
}
