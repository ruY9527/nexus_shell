import SwiftUI

/// 内置轻量文本查看与编辑器：只读 / 编辑共用，保存前检测内容是否变化。
@MainActor
struct RemoteTextEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: FileBrowserViewModel
    let item: RemoteFileItem

    private var hasChanges: Bool { viewModel.editorText != viewModel.originalEditorText }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if hasChanges {
                    Text("Unsaved changes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(6)
                        .background(Color.orange)
                }
                TextEditor(text: $viewModel.editorText)
                    .font(NexusTheme.mono(12))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                HStack {
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(viewModel.editorText.utf8.count), countStyle: .file)) / 1 MB")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { viewModel.editorItem = nil; dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await viewModel.saveTextEditor()
                            dismiss()
                        }
                    }
                    .disabled(!hasChanges || viewModel.isLoading)
                }
            }
        }
    }
}
