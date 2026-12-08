import SwiftUI
import SwiftData

@MainActor
struct QuickCommandsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: TerminalViewModel
    @State private var searchText = ""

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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
        }
    }

    /// 点击行：填入输入框（不自动执行）；右侧独立播放按钮直接执行。
    private func commandRow(_ command: QuickCommand) -> some View {
        HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                viewModel.currentInput = command.command
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: command.icon)
                        .foregroundStyle(palette.brandAccent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(command.name).font(.body).foregroundStyle(palette.primaryText)
                        Text(command.command).font(NexusTheme.mono(11)).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.impact(.medium)
                viewModel.sendCommand(command.command)
                dismiss()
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
