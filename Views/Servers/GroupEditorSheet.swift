import SwiftUI
import SwiftData

// MARK: - 分组编辑器

@MainActor
struct GroupEditorSheet: View {
    let mode: GroupSheetMode
    let viewModel: ServerListViewModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var name: String
    @State private var icon: String
    @State private var color: String

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private let icons = ["folder.fill", "server.rack", "testtube.2", "hammer.fill", "person.fill", "star.fill", "bolt.fill", "cloud.fill"]
    private let colors = ["#FF3B30", "#FF9500", "#34C759", "#007AFF", "#AF52DE", "#5AC8FA"]

    init(mode: GroupSheetMode, viewModel: ServerListViewModel?) {
        self.mode = mode
        self.viewModel = viewModel
        switch mode {
        case .add:
            _name = State(initialValue: "")
            _icon = State(initialValue: "folder.fill")
            _color = State(initialValue: "#007AFF")
        case .edit(let group):
            _name = State(initialValue: group.name)
            _icon = State(initialValue: group.icon)
            _color = State(initialValue: group.color)
        }
    }

    var body: some View {
        Form {
            Section("Details") {
                TextField("Group Name", text: $name)
                LabeledContent("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 10) {
                        ForEach(icons, id: \.self) { ic in
                            Image(systemName: ic)
                                .font(.system(size: 16))
                                .foregroundStyle(icon == ic ? .white : palette.secondaryText)
                                .frame(width: 32, height: 32)
                                .background(icon == ic ? palette.brand : palette.elevated)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .onTapGesture { icon = ic }
                        }
                    }
                }
                LabeledContent("Color") {
                    HStack(spacing: 8) {
                        ForEach(colors, id: \.self) { c in
                            Circle()
                                .fill(Color(hex: c))
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if color == c {
                                        Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                    }
                                }
                                .onTapGesture { color = c }
                        }
                        ColorPicker("", selection: Binding(
                            get: { Color(hex: color) },
                            set: { color = $0.hexString }
                        ))
                        .labelsHidden()
                        .frame(width: 28, height: 28)
                    }
                }
            }
        }
        .navigationTitle(mode.id.hasPrefix("group-add") ? "New Group" : "Edit Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    switch mode {
                    case .add:
                        viewModel?.addGroup(ServerGroup(name: name, icon: icon, color: color, sortOrder: viewModel?.groups.count ?? 0))
                    case .edit(let group):
                        viewModel?.updateGroup(group, name: name, icon: icon, color: color)
                    }
                    dismiss()
                }
            }
        }
    }
}
