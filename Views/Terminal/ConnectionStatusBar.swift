import SwiftUI

/// 终端会话状态条：连接状态、网络可达性、地址与断线重连入口。
@MainActor
struct ConnectionStatusBar: View {
    @Bindable var viewModel: TerminalViewModel
    @Environment(\.colorScheme) private var colorScheme
    /// 系统级网络监测（@Observable，读取属性即建立依赖）
    private var network: NetworkMonitor { NetworkMonitor.shared }

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            NXStatusDot(status: status)
            Text(statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(statusColor)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(server.displayAddress)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.muted)
                .lineLimit(1)

            // 断线时显示 Reconnect 胶囊；离线时禁用，避免无意义的连接风暴
            if !viewModel.isConnected && !viewModel.isConnecting {
                Button {
                    HapticManager.impact(.light)
                    Task { await viewModel.reconnect() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Reconnect")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(network.isOffline ? palette.muted : palette.brand)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(network.isOffline)
                .accessibilityHint(reconnectHint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.elevated)
        .task { network.start() }
    }

    /// 文案优先级：完全离线 > 已连接 > 连接中 > 已断开。
    private var statusText: String {
        if network.isOffline { return network.offlineHint() }
        return viewModel.statusText
    }

    private var statusColor: Color {
        if network.isOffline { return palette.error }
        return palette.secondaryText
    }

    private var reconnectHint: Text {
        network.isOffline
            ? Text("Waiting for network")
            : Text("Reconnect to server")
    }

    private var status: NXConnectionStatus {
        if network.isOffline && !viewModel.isConnected { return .disconnected }
        if viewModel.isConnected { return .connected }
        if viewModel.isConnecting { return .connecting }
        return .disconnected
    }

    private var server: Server { viewModel.server }
}
