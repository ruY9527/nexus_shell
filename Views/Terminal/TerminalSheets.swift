import SwiftUI
import SwiftData

@MainActor
struct QuickCommandsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: TerminalViewModel
    @State private var searchText = ""
    /// 含 `{{param}}` 占位符的片段：先进入参数面板，再插回/执行。
    @State private var snippetTarget: SnippetRequest?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var filtered: [QuickCommand] {
        let all = viewModel.quickCommands
        if searchText.isEmpty { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.command.localizedCaseInsensitiveContains(searchText)
        }
    }

    private struct CommandGroup: Identifiable {
        let category: String
        let commands: [QuickCommand]
        var id: String { category }
    }

    private var grouped: [CommandGroup] {
        let categories = Array(Set(filtered.map { $0.category })).sorted()
        return categories.map { cat in CommandGroup(category: cat, commands: filtered.filter { $0.category == cat }) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No Quick Commands",
                        systemImage: "bolt.slash",
                        description: Text("No commands match your search")
                    )
                } else {
                    List {
                        ForEach(grouped) { group in
                            Section(group.category) {
                                ForEach(group.commands) { command in
                                    commandRow(command)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText, prompt: "Search commands...")
            .navigationTitle(Text("Quick Commands", comment: "Sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: Binding(
                get: { snippetTarget != nil },
                set: { if !$0 { snippetTarget = nil } }
            )) {
                if let target = snippetTarget {
                    SnippetParameterSheet(
                        snippetName: target.name,
                        template: target.template,
                        onInsert: { text in
                            viewModel.currentInput = text
                            snippetTarget = nil
                            dismiss()
                        },
                        onRun: { text in
                            viewModel.sendCommand(text)
                            snippetTarget = nil
                            dismiss()
                        }
                    )
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
        }
    }

    /// 点击行：填入输入框（不自动执行）；右侧独立播放按钮直接执行。
    /// 含 `{{param}}` 占位符的片段会先进入参数面板，由面板决定插入还是执行。
    private func commandRow(_ command: QuickCommand) -> some View {
        let isTemplate = SnippetTemplateParser.isTemplate(command.command)
        return HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                if isTemplate {
                    snippetTarget = SnippetRequest(id: command.id, name: command.name, template: command.command)
                } else {
                    viewModel.currentInput = command.command
                    dismiss()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: command.icon)
                        .foregroundStyle(palette.brandAccent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(command.name).font(.body).foregroundStyle(palette.primaryText)
                            if isTemplate {
                                Image(systemName: "curlybraces")
                                    .font(.caption2)
                                    .foregroundStyle(palette.brandAccent)
                                    .accessibilityLabel(Text("Takes parameters"))
                            }
                        }
                        Text(command.command).font(NexusTheme.mono(11)).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.impact(.medium)
                if isTemplate {
                    snippetTarget = SnippetRequest(id: command.id, name: command.name, template: command.command)
                } else {
                    viewModel.sendCommand(command.command)
                    dismiss()
                }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.connected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Execute")
        }
    }
}

@MainActor
struct CommandHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: TerminalViewModel
    @State private var searchText = ""

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var filtered: [String] {
        let all = viewModel.recentCommands
        if searchText.isEmpty { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No History",
                        systemImage: "clock",
                        description: Text("Commands you run will appear here")
                    )
                } else {
                    List {
                        ForEach(filtered, id: \.self) { command in
                            historyRow(command)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText, prompt: "Search history...")
            .navigationTitle(Text("Command History", comment: "Sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
        }
    }

    private func historyRow(_ command: String) -> some View {
        HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                viewModel.currentInput = command
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(palette.muted)
                    Text(command).font(NexusTheme.mono(13)).foregroundStyle(palette.primaryText)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.impact(.medium)
                viewModel.sendCommand(command)
                dismiss()
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.connected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Execute")

            Button(role: .destructive) {
                viewModel.deleteHistoryCommand(command)
            } label: {
                Image(systemName: "trash").font(.caption).foregroundStyle(palette.error)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")
        }
    }
}
