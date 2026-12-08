import SwiftUI
import SwiftData

// MARK: - 快捷命令编辑器（新增 / 编辑）

@MainActor
struct QuickCommandEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let viewModel: SettingsViewModel
    var editing: QuickCommand?

    @State private var name: String = ""
    @State private var commandText: String = ""
    @State private var icon: String = "terminal.fill"
    @State private var category: String = "General"

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private let icons = ["terminal.fill", "bolt.fill", "folder.fill", "doc.text.fill",
                         "info.circle.fill", "server.rack", "shippingbox.fill", "network"]
    private let categories = ["General", "System", "Network", "Docker", "Files", "Custom"]

    init(viewModel: SettingsViewModel, editing: QuickCommand?) {
        self.viewModel = viewModel
        self.editing = editing
        if let command = editing {
            _name = State(initialValue: command.name)
            _commandText = State(initialValue: command.command)
            _icon = State(initialValue: command.icon)
            _category = State(initialValue: command.category)
        }
    }

    var body: some View {
        Form {
            Section("Command") {
                TextField("Name", text: $name)
                TextField("Command", text: $commandText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }

            Section("Icon") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    ForEach(icons, id: \.self) { item in
                        Image(systemName: item)
                            .font(.title2)
                            .frame(width: 44, height: 44)
                            .background(icon == item ? palette.brand.opacity(0.2) : Color.clear)
                            .foregroundStyle(icon == item ? palette.brandAccent : palette.secondaryText)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .onTapGesture { icon = item }
                    }
                }
            }

            Section("Category") {
                Picker("Category", selection: $category) {
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
            }
        }
        .navigationTitle(editing == nil ? String(localized: "Add Quick Command") : String(localized: "Edit Quick Command"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let command = editing {
                        viewModel.updateQuickCommand(command, name: name, command: commandText, icon: icon, category: category)
                    } else {
                        let cmd = QuickCommand(name: name, command: commandText, icon: icon, category: category, sortOrder: viewModel.quickCommands.count)
                        viewModel.addQuickCommand(cmd)
                    }
                    dismiss()
                }
                .disabled(name.isEmpty || commandText.isEmpty)
            }
        }
    }
}
