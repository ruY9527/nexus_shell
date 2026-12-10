import SwiftUI
import UIKit

/// 批量执行结果：状态筛选、关键字搜索、单台复制与逐条输出。
///
/// 从 `BatchCommandView` 拆出，避免主页面超过单文件行数上限。
@MainActor
struct BatchCommandResultsSection: View {
    @Bindable var viewModel: BatchCommandViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedID: UUID?

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        if !viewModel.results.isEmpty {
            Section {
                filterPicker

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                    TextField("Filter results", text: $viewModel.resultSearchText)
                        .font(.callout)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }

                if viewModel.filteredResults.isEmpty {
                    Text("No results match the current filter")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(viewModel.filteredResults) { result in
                        row(result)
                    }
                }
            } header: {
                HStack {
                    Text("Results")
                    Spacer()
                    Text("\(viewModel.succeededCount) ok · \(viewModel.failedCount) failed")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
    }

    private var filterPicker: some View {
        Picker("Filter", selection: $viewModel.resultFilter) {
            ForEach(BatchResultFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel(String(localized: "Filter results by status"))
    }

    private func row(_ result: BatchCommandResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(result.succeeded ? palette.connected : palette.error)
                Text(result.serverName).font(.headline)
                Spacer()
                Text(BatchReportBuilder.durationText(result.duration))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Button {
                    UIPasteboard.general.string = viewModel.copyText(for: result)
                    copiedID = result.id
                    HapticManager.notification(.success)
                } label: {
                    Image(systemName: copiedID == result.id ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copiedID == result.id ? palette.connected : palette.brandAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Copy this result"))
            }

            if let error = result.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(palette.error)
                    .textSelection(.enabled)
            } else {
                Text(result.output.isEmpty ? String(localized: "No output") : result.output)
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .lineLimit(12)
            }
        }
        .padding(.vertical, 4)
    }
}
