import SwiftUI

/// 远端文件列表行：主内容按钮与右侧菜单是同级兄弟视图，避免手势冲突。
@MainActor
struct FileBrowserRow: View {
    let item: RemoteFileItem
    let palette: NexusTheme.Palette
    let onOpen: () -> Void
    let onDetails: () -> Void
    let onEdit: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc")
                        .foregroundStyle(item.isDirectory ? palette.brand : palette.secondaryText)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).foregroundStyle(palette.primaryText)
                        if !item.isDirectory {
                            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Spacer()
                    Image(systemName: item.isDirectory ? "chevron.right" : "square.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDirectory ? "Open folder \(item.name)" : "Download \(item.name)")

            Menu {
                Button { onDetails() } label: {
                    Label("File Details", systemImage: "info.circle")
                }
                if !item.isDirectory {
                    Button { onEdit() } label: {
                        Label("View or Edit Text", systemImage: "doc.text")
                    }
                }
                Button { onRename() } label: {
                    Label("Rename or Move", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) { onDelete() } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "Actions for \(item.name)"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
            Button(action: onRename) {
                Label("Rename", systemImage: "pencil")
            }
            .tint(palette.brand)
        }
        .contextMenu {
            Button { onDetails() } label: { Label("File Details", systemImage: "info.circle") }
            if !item.isDirectory {
                Button { onEdit() } label: { Label("View or Edit Text", systemImage: "doc.text") }
            }
            Button { onRename() } label: { Label("Rename or Move", systemImage: "pencil") }
        }
        .listRowBackground(palette.card)
    }
}
