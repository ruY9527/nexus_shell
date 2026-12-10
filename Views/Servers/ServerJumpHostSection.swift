import SwiftUI

/// 服务器编辑页的「跳板机」选择区。
///
/// 单独成文件的原因：表单本身已接近单文件行数上限，且跳板机校验提示需要与
/// `JumpHostResolver` 的错误语义保持一致，独立后更容易被单独审视和复用。
@MainActor
struct ServerJumpHostSection: View {
    @Binding var selection: UUID?
    let candidates: [Server]
    /// 由 `ServerEditViewModel.jumpHostValidationError(candidates:)` 计算后传入，nil 表示合法。
    let validationMessage: String?
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        Section {
            Picker("Jump Host", selection: $selection) {
                Text("Direct connection").tag(nil as UUID?)
                ForEach(candidates) { candidate in
                    Label(candidate.name, systemImage: "arrow.triangle.branch")
                        .tag(candidate.id as UUID?)
                }
            }
            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(palette.error)
            }
        } header: {
            Text("Network")
        } footer: {
            Text("Traffic reaches this server through the selected jump host. Both hops are verified with host key pinning.")
        }
    }
}
