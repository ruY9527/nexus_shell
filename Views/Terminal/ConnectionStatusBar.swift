import SwiftUI

/// 终端会话状态条：连接状态、地址与断线重连入口。
@MainActor
struct ConnectionStatusBar: View {
    @Bindable var viewModel: TerminalViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            NXStatusDot(status: status)
            Text(viewModel.statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)

            Spacer()

            Text(server.displayAddress)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.muted)
                .lineLimit(1)

            // 断线时显示 Reconnect 胶囊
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
                    .background(palette.brand)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.elevated)
    }

    private var status: NXConnectionStatus {
        if viewModel.isConnected { return .connected }
        if viewModel.isConnecting { return .connecting }
        return .disconnected
    }

    private var server: Server { viewModel.server }
}
