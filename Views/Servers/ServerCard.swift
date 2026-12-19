import SwiftUI

// MARK: - 服务器卡片

@MainActor
struct ServerCard: View {
    let server: Server
    let sessionManager: TerminalSessionManager
    let palette: NexusTheme.Palette
    let healthStatus: HealthCheckStatus
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onCopySSH: () -> Void
    let onBrowseFiles: () -> Void
    let onPortForward: () -> Void
    let onHealthCheck: () -> Void
    let onMonitor: () -> Void
    let onServiceControl: () -> Void
    let onLogTailer: () -> Void

    private var serverSessions: [TerminalViewModel] {
        sessionManager.sessions.values.filter { $0.server.id == server.id }
    }
    private var isSessionActive: Bool { !serverSessions.isEmpty }
    private var healthColor: Color {
        switch healthStatus {
        case .healthy: return palette.connected
        case .warning: return palette.connecting
        case .critical: return palette.error
        default: return palette.muted
        }
    }
    private var sessionStatus: NXConnectionStatus {
        if serverSessions.contains(where: { $0.isConnected }) { return .connected }
        if serverSessions.contains(where: { $0.isConnecting }) { return .connecting }
        return .disconnected
    }

    var body: some View {
        HStack(spacing: 13) {
            // 左侧/中间主体：独立 Button 触发连接，contentShape 保证整块可点
            Button(action: onSelect) {
                HStack(spacing: 13) {
                    NXServerAvatar(name: server.name, color: Color(hex: server.color), systemImage: "server.rack")
                        .overlay(alignment: .topTrailing) {
                            if isSessionActive {
                                NXStatusDot(status: sessionStatus)
                                    .offset(x: 2, y: -2)
                            }
                        }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(server.name)
                                .font(.headline)
                                .foregroundStyle(palette.primaryText)
                            // 认证方式微标
                            Image(systemName: server.authMethod == .privateKey ? "key.fill" : "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                            // 最近一次巡检状态徽标（未检测时不占位）
                            if healthStatus != .notChecked {
                                Image(systemName: healthStatus.symbolName)
                                    .font(.caption2)
                                    .foregroundStyle(healthColor)
                                    .accessibilityLabel(healthStatus.displayName)
                            }
                        }
                        Text(server.displayAddress)
                            .font(NexusTheme.mono(12))
                            .foregroundStyle(palette.secondaryText)
                        if !server.tags.isEmpty {
                            HStack(spacing: 5) {
                                ForEach(server.tags.prefix(3), id: \.self) { tag in
                                    NXTagCapsule(text: tag)
                                }
                            }
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        if let last = server.lastConnected {
                            Text(last.relativeFormatted)
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.muted)
                    }
                }
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            // 右侧更多操作：与主体按钮同级，独立响应，避免手势冲突
            Menu {
                Button { onSelect() } label: { Label("Connect", systemImage: "terminal") }
                Button { onMonitor() } label: { Label("Live Monitor", systemImage: "gauge.with.dots.needle.67percent") }
                Button { onServiceControl() } label: { Label("Services & Containers", systemImage: "shippingbox") }
            Button { onLogTailer() } label: { Label("Log Tailer", systemImage: "doc.text.magnifyingglass") }
                Button { onHealthCheck() } label: { Label("Health Check", systemImage: "waveform.path.ecg") }
                Button { onEdit() } label: { Label("Edit Server", systemImage: "pencil") }
                Button { onBrowseFiles() } label: { Label("Browse Files", systemImage: "folder") }
                Button { onPortForward() } label: { Label("Port Forwarding", systemImage: "arrow.left.arrow.right") }
                Button { onCopySSH() } label: { Label("Copy SSH Command", systemImage: "doc.on.doc") }
                Divider()
                Button(role: .destructive) { onDelete() } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "More Actions"))
        }
        .padding(14)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button(action: onEdit) { Label("Edit", systemImage: "pencil") }.tint(.blue)
        }
        .contextMenu {
            Button { onSelect() } label: { Label("Connect", systemImage: "terminal") }
            Button { onMonitor() } label: { Label("Live Monitor", systemImage: "gauge.with.dots.needle.67percent") }
            Button { onServiceControl() } label: { Label("Services & Containers", systemImage: "shippingbox") }
            Button { onLogTailer() } label: { Label("Log Tailer", systemImage: "doc.text.magnifyingglass") }
            Button { onHealthCheck() } label: { Label("Health Check", systemImage: "waveform.path.ecg") }
            Button { onBrowseFiles() } label: { Label("Browse Files", systemImage: "folder") }
            Button { onPortForward() } label: { Label("Port Forwarding", systemImage: "arrow.left.arrow.right") }
            Button { onEdit() } label: { Label("Edit Server", systemImage: "pencil") }
            Button { onCopySSH() } label: { Label("Copy SSH Command", systemImage: "doc.on.doc") }
            Divider()
            Button(role: .destructive) { onDelete() } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
