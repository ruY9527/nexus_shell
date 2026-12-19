import SwiftUI
import SwiftData
import UIKit

/// Docker 容器与 systemd 服务轻量管理面板。
@MainActor
struct ServiceControlView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var viewModel: ServiceControlViewModel
    @State private var pendingRequest: PendingAction?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private enum PendingAction: Identifiable {
        case docker(DockerContainerItem, ServiceControlAction)
        case systemd(SystemdUnitItem, ServiceControlAction)

        var id: String {
            switch self {
            case .docker(let item, let action): return "docker-\(item.id)-\(action.rawValue)"
            case .systemd(let item, let action): return "systemd-\(item.name)-\(action.rawValue)"
            }
        }

        var action: ServiceControlAction {
            switch self {
            case .docker(_, let action), .systemd(_, let action): return action
            }
        }

        var targetName: String {
            switch self {
            case .docker(let item, _): return item.name
            case .systemd(let item, _): return item.name
            }
        }
    }

    init(server: Server) {
        _viewModel = State(initialValue: ServiceControlViewModel(server: server))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker(String(localized: "Service Type", comment: "Service control tab picker"), selection: $viewModel.selectedTab) {
                    Text("Docker").tag(ServiceControlTab.docker)
                    Text("systemd").tag(ServiceControlTab.systemd)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if let feedback = viewModel.actionFeedback {
                    HStack {
                        Text(feedback).font(.caption.weight(.medium)).foregroundStyle(palette.connected)
                        Spacer()
                        Button { viewModel.actionFeedback = nil } label: {
                            Image(systemName: "xmark").font(.caption2).foregroundStyle(palette.connected)
                        }.buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(palette.connectedTint)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 16)
                }

                contentList
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle(String(localized: "Services & Containers", comment: "Service control title"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $viewModel.searchText, prompt: String(localized: "Filter services or containers...", comment: "Service control search"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Done", comment: "Done button")) { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(viewModel.isLoading)
                    .accessibilityLabel(String(localized: "Refresh", comment: "Refresh button"))
                }
            }
            .hostKeyConfirmation(
                decision: viewModel.pendingHostKey,
                onTrust: { decision in Task { await viewModel.trustHostKeyAndReconnect(decision) } },
                onReject: { viewModel.rejectHostKey() },
                onDismiss: { viewModel.pendingHostKey = nil }
            )
            .alert(
                Text(alertTitle),
                isPresented: Binding(
                    get: { pendingRequest != nil },
                    set: { if !$0 { pendingRequest = nil } }
                ),
                presenting: pendingRequest
            ) { req in
                Button(role: req.action.isDestructive ? .destructive : nil) {
                    pendingRequest = nil
                    execute(req)
                } label: {
                    Text(req.action.rawValue.capitalized)
                }
                Button(role: .cancel) {
                    pendingRequest = nil
                } label: {
                    Text(String(localized: "Cancel", comment: "Cancel button"))
                }
            } message: { req in
                Text(req.targetName)
            }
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
            .sheet(isPresented: Binding(
                get: { viewModel.logTitle != nil },
                set: { if !$0 { viewModel.dismissLogs() } }
            )) {
                logSheet
            }
            .onAppear {
                viewModel.configure(modelContext: modelContext)
                Task { await viewModel.start() }
            }
            .onDisappear {
                viewModel.stop()
            }
        }
    }

    // MARK: - 列表主体

    @ViewBuilder
    private var contentList: some View {
        if viewModel.isLoading && viewModel.snapshot == nil {
            Spacer()
            ProgressView(String(localized: "Loading services...", comment: "Loading services"))
            Spacer()
        } else if let error = viewModel.errorMessage, viewModel.snapshot == nil {
            ContentUnavailableView {
                Label(String(localized: "Connection Failed", comment: "Connection failed title"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(String(localized: "Retry", comment: "Retry button")) {
                    Task { await viewModel.refresh() }
                }
            }
        } else {
            switch viewModel.selectedTab {
            case .docker: dockerList
            case .systemd: systemdList
            }
        }
    }

    @ViewBuilder
    private var dockerList: some View {
        if viewModel.snapshot?.dockerAvailable == false {
            ContentUnavailableView(
                String(localized: "Docker Unavailable", comment: "Docker unavailable title"),
                systemImage: "shippingbox",
                description: Text(String(localized: "Docker is not installed or accessible for this user.", comment: "Docker unavailable description"))
            )
        } else if viewModel.filteredContainers.isEmpty {
            ContentUnavailableView(
                String(localized: "No Containers", comment: "No containers title"),
                systemImage: "shippingbox"
            )
        } else {
            List(viewModel.filteredContainers) { container in
                HStack(spacing: 12) {
                    Circle()
                        .fill(container.isRunning ? palette.connected : palette.muted)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(container.name).font(.headline).foregroundStyle(palette.primaryText)
                        Text(container.image).font(NexusTheme.mono(11)).foregroundStyle(palette.secondaryText).lineLimit(1)
                        Text(container.status).font(.caption2).foregroundStyle(palette.muted).lineLimit(1)
                    }
                    Spacer()
                    Menu {
                        Button { Task { await viewModel.loadDockerLogs(for: container) } } label: {
                            Label(String(localized: "View Logs", comment: "View logs action"), systemImage: "doc.text")
                        }
                        Divider()
                        Button { pendingRequest = .docker(container, .start) } label: {
                            Label(String(localized: "Start", comment: "Start action"), systemImage: "play.fill")
                        }.disabled(container.isRunning || viewModel.isPerformingAction)
                        Button { pendingRequest = .docker(container, .restart) } label: {
                            Label(String(localized: "Restart", comment: "Restart action"), systemImage: "arrow.clockwise")
                        }.disabled(viewModel.isPerformingAction)
                        Button(role: .destructive) { pendingRequest = .docker(container, .stop) } label: {
                            Label(String(localized: "Stop", comment: "Stop action"), systemImage: "stop.fill")
                        }.disabled(!container.isRunning || viewModel.isPerformingAction)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(palette.secondaryText)
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(palette.card)
            }
            .scrollContentBackground(.hidden)
            .refreshable { await viewModel.refresh() }
        }
    }

    @ViewBuilder
    private var systemdList: some View {
        if viewModel.snapshot?.systemdAvailable == false {
            ContentUnavailableView(
                String(localized: "systemd Unavailable", comment: "systemd unavailable title"),
                systemImage: "gearshape.2",
                description: Text(String(localized: "systemctl is not available on this host.", comment: "systemd unavailable description"))
            )
        } else if viewModel.filteredUnits.isEmpty {
            ContentUnavailableView(
                String(localized: "No Services", comment: "No systemd services title"),
                systemImage: "gearshape.2"
            )
        } else {
            List(viewModel.filteredUnits) { unit in
                HStack(spacing: 12) {
                    Circle()
                        .fill(unit.isFailed ? palette.error : (unit.isActive ? palette.connected : palette.muted))
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(unit.name).font(NexusTheme.mono(13, weight: .semibold)).foregroundStyle(palette.primaryText)
                        Text("\(unit.activeState) (\(unit.subState))").font(.caption2).foregroundStyle(palette.secondaryText)
                        if !unit.description.isEmpty {
                            Text(unit.description).font(.caption2).foregroundStyle(palette.muted).lineLimit(1)
                        }
                    }
                    Spacer()
                    Menu {
                        Button { Task { await viewModel.loadSystemdLogs(for: unit) } } label: {
                            Label(String(localized: "View Logs", comment: "View logs action"), systemImage: "doc.text")
                        }
                        Divider()
                        Button { pendingRequest = .systemd(unit, .start) } label: {
                            Label(String(localized: "Start", comment: "Start action"), systemImage: "play.fill")
                        }.disabled(unit.isActive || viewModel.isPerformingAction)
                        Button { pendingRequest = .systemd(unit, .restart) } label: {
                            Label(String(localized: "Restart", comment: "Restart action"), systemImage: "arrow.clockwise")
                        }.disabled(viewModel.isPerformingAction)
                        Button(role: .destructive) { pendingRequest = .systemd(unit, .stop) } label: {
                            Label(String(localized: "Stop", comment: "Stop action"), systemImage: "stop.fill")
                        }.disabled(!unit.isActive || viewModel.isPerformingAction)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(palette.secondaryText)
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(palette.card)
            }
            .scrollContentBackground(.hidden)
            .refreshable { await viewModel.refresh() }
        }
    }

    // MARK: - 日志弹窗

    private var logSheet: some View {
        NavigationStack {
            Group {
                if viewModel.isLoadingLogs {
                    ProgressView()
                } else {
                    ScrollView {
                        Text(viewModel.logContent.isEmpty ? String(localized: "No logs available", comment: "Empty logs") : viewModel.logContent)
                            .font(NexusTheme.mono(11))
                            .foregroundStyle(palette.primaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle(viewModel.logTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Done", comment: "Done button")) { viewModel.dismissLogs() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = viewModel.logContent
                        HapticManager.notification(.success)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .disabled(viewModel.logContent.isEmpty)
                    .accessibilityLabel(String(localized: "Copy Logs", comment: "Copy logs button"))
                }
            }
        }
    }

    private var alertTitle: String {
        guard let req = pendingRequest else { return "" }
        return String(localized: "Confirm \(req.action.rawValue.capitalized)?", comment: "Service action confirmation title")
    }

    private func execute(_ req: PendingAction) {
        switch req {
        case .docker(let container, let action):
            Task { await viewModel.runDockerAction(action, on: container) }
        case .systemd(let unit, let action):
            Task { await viewModel.runSystemdAction(action, on: unit) }
        }
    }
}
