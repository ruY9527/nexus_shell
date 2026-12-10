import SwiftUI
import SwiftData

/// 单台服务器的端口转发管理入口（可从服务器卡片或终端菜单进入）。
@MainActor
struct PortForwardView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \Server.name) private var allServers: [Server]

    let server: Server

    @State private var viewModel: PortForwardViewModel?
    @State private var editingRule: PortForwardRule?
    @State private var isAdding = false

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    content(viewModel)
                } else {
                    ProgressView("Loading...")
                }
            }
            .navigationTitle("Port Forwarding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isAdding = true
                    } label: {
                        Label("Add Tunnel", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAdding) {
                if let viewModel {
                    NavigationStack {
                        PortForwardRuleEditorSheet(rule: nil, serverID: server.id) {
                            viewModel.loadRules(for: server.id)
                        }
                    }
                }
            }
            .sheet(item: $editingRule) { rule in
                if let viewModel {
                    NavigationStack {
                        PortForwardRuleEditorSheet(rule: rule, serverID: server.id) {
                            viewModel.loadRules(for: server.id)
                        }
                    }
                }
            }
            .alert("Error", isPresented: Binding(
                get: { viewModel?.errorMessage != nil },
                set: { if !$0 { viewModel?.errorMessage = nil } }
            )) {
                Button("OK") { viewModel?.errorMessage = nil }
            } message: {
                Text(viewModel?.errorMessage ?? "")
            }
            .onAppear {
                guard viewModel == nil else { return }
                let model = PortForwardViewModel(modelContext: modelContext)
                model.loadRules(for: server.id)
                viewModel = model
            }
        }
    }

    @ViewBuilder
    private func content(_ viewModel: PortForwardViewModel) -> some View {
        List {
            Section {
                Label(server.displayAddress, systemImage: "server.rack")
                    .font(NexusTheme.mono(12))
                if server.jumpHostId != nil {
                    Label(String(localized: "Tunnels use this server's jump host chain", comment: "Port forward jump host note"),
                          systemImage: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            } header: {
                Text("Server")
            }

            if viewModel.rules.isEmpty {
                Section {
                    Text("No tunnels yet. Tunnels stay active only while this app is running.")
                        .foregroundStyle(palette.secondaryText)
                }
            } else {
                Section {
                    ForEach(viewModel.rules) { rule in
                        ruleRow(rule, viewModel: viewModel)
                    }
                    .onDelete { offsets in
                        let snapshot = offsets.map { viewModel.rules[$0] }
                        snapshot.forEach { viewModel.delete($0) }
                    }
                } header: {
                    Text("Tunnels")
                } footer: {
                    Text("Local tunnels listen on 127.0.0.1 of this device. Remote tunnels listen on the server.")
                }
            }
        }
    }

    private func ruleRow(_ rule: PortForwardRule, viewModel: PortForwardViewModel) -> some View {
        let status = viewModel.status(for: rule)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(rule.direction.summaryPrefix)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(palette.brand.opacity(0.16))
                    .foregroundStyle(palette.brandAccent)
                    .clipShape(Capsule())
                Text(rule.name.isEmpty ? rule.commandPreview : rule.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                statusPill(status)
            }

            Text(rule.commandPreview)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)

            if case .failed(let message) = status {
                Text(message).font(.caption).foregroundStyle(palette.error)
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await viewModel.toggle(rule: rule, allServers: allServers)
                    }
                } label: {
                    Label(
                        status.isBusy ? String(localized: "Stop Tunnel") : String(localized: "Start Tunnel"),
                        systemImage: status.isBusy ? "stop.circle" : "play.circle"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Button {
                    editingRule = rule
                } label: {
                    Label("Edit", systemImage: "pencil").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Spacer()

                if rule.autoStart {
                    Text("Auto")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func statusPill(_ status: PortForwardStatus) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(status.isRunning ? palette.connected : (status.isBusy ? palette.connecting : palette.muted))
                .frame(width: 6, height: 6)
            Text(status.displayText)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
    }
}
