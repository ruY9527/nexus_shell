import SwiftUI

/// 终端会话内紧凑搜索条：忽略大小写、命中计数与上一处/下一处跳转。
@MainActor
struct TerminalSearchBar: View {
    @Bindable var viewModel: TerminalViewModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.secondaryText)
            TextField("Search output", text: Binding(
                get: { viewModel.searchQuery },
                set: { viewModel.updateSearch($0) }
            ))
            .textFieldStyle(.plain)
            .font(NexusTheme.mono(13))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .focused($isFocused)
            .onSubmit { viewModel.moveSearch(forward: true) }

            Text(viewModel.searchStatus)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)

            Button { viewModel.moveSearch(forward: false) } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(viewModel.searchMatches.isEmpty)
            .accessibilityLabel("Previous Match")

            Button { viewModel.moveSearch(forward: true) } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(viewModel.searchMatches.isEmpty)
            .accessibilityLabel("Next Match")

            Button { viewModel.closeSearch() } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .accessibilityLabel("Close Search")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.elevated)
        .onAppear { isFocused = true }
    }
}
