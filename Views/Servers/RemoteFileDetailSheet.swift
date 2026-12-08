import SwiftUI
import UIKit

/// 远端文件属性与 POSIX 权限编辑。
@MainActor
struct RemoteFileDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: FileBrowserViewModel
    let item: RemoteFileItem

    @State private var permissionInput = ""
    @State private var showCopyConfirmation = false

    private let triples: [(title: String, offset: UInt32)] = [
        (String(localized: "Owner"), 0o400),
        (String(localized: "Group"), 0o040),
        (String(localized: "Others"), 0o004)
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Path") {
                    Text(item.path)
                        .font(NexusTheme.mono(11))
                        .textSelection(.enabled)
                    Button { copyPath() } label: {
                        Label("Copy Full Path", systemImage: "doc.on.doc")
                    }
                }
                Section("Information") {
                    LabeledContent("Type", value: item.isDirectory ? String(localized: "Directory") : String(localized: "File"))
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    if let date = item.modificationDate {
                        LabeledContent("Modified", value: date.shortFormatted)
                    }
                    LabeledContent("Permissions", value: item.permissionsDescription)
                }
                Section("Permissions") {
                    TextField("Octal (e.g. 0644)", text: $permissionInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.asciiCapable)
                    ForEach(triples, id: \.title) { triple in
                        HStack(spacing: 12) {
                            Text(triple.title).frame(width: 60, alignment: .leading)
                            toggle(for: triple.offset | 0o400, label: "r")
                            toggle(for: triple.offset | 0o200, label: "w")
                            toggle(for: triple.offset | 0o100, label: "x")
                        }
                    }
                }
            }
            .navigationTitle("File Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let value = RemoteFilePermissions.parse(permissionInput) else { return }
                        Task { await viewModel.updatePermissions(value); dismiss() }
                    }
                }
            }
            .onAppear {
                if let permissions = item.permissions {
                    permissionInput = RemoteFilePermissions(rawValue: permissions).octal
                }
            }
            .onChange(of: item.permissions) { _, newValue in
                if let newValue {
                    permissionInput = RemoteFilePermissions(rawValue: newValue).octal
                }
            }
            .alert("Path Copied", isPresented: $showCopyConfirmation) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func toggle(for bit: UInt32, label: String) -> some View {
        Toggle(isOn: Binding(
            get: {
                guard let value = RemoteFilePermissions.parse(permissionInput) else { return false }
                return value & bit != 0
            },
            set: { enabled in
                var value = RemoteFilePermissions.parse(permissionInput) ?? 0
                if enabled { value |= bit } else { value &= ~bit }
                permissionInput = RemoteFilePermissions(rawValue: value).octal
            }
        )) {
            Text(label)
        }
        .labelsHidden()
    }

    private func copyPath() {
        UIPasteboard.general.string = item.path
        showCopyConfirmation = true
    }
}
