import SwiftUI

/// 连接失败诊断卡片：重试与直接编辑配置入口。
@MainActor
struct ConnectionFailureCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let error: String
    let onRetry: () -> Void
    let onEdit: () -> Void

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.error)
                Text("Connection Failed")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
            }
            Text(error)
                .font(NexusTheme.mono(11))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(3)
            HStack(spacing: 10) {
                Button(action: onRetry) {
                    Label("Retry Connection", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.brand)

                Button(action: onEdit) {
                    Label("Edit Server", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(palette.error.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(palette.error.opacity(0.3), lineWidth: 0.5)
        }
    }
}
