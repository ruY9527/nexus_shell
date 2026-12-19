import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

/// 独立日志尾随查看器（`tail -n` / `journalctl -u`）。
@MainActor
struct LogTailerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var viewModel: LogTailerViewModel
    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    init(server: Server) {
        _viewModel = State(initialValue: LogTailerViewModel(server: server))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                sourceControls

                filterBar

                if let error = viewModel.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.error)
                        Text(error).font(.caption).foregroundStyle(palette.primaryText).lineLimit(2)
                        Spacer()
                        Button(String(localized: "Retry", comment: "Retry button")) {
                            Task { await viewModel.refreshNow() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(10)
                    .background(palette.errorTint)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 16)
                }

                logContentView
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle(String(localized: "Log Tailer", comment: "Log tailer title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Done", comment: "Done button")) { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        viewModel.togglePause()
                    } label: {
                        Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                    }
                    .accessibilityLabel(viewModel.isPaused ? String(localized: "Resume", comment: "Resume monitoring") : String(localized: "Pause", comment: "Pause monitoring"))

                    Menu {
                        Button {
                            Task { await viewModel.refreshNow() }
                        } label: {
                            Label(String(localized: "Refresh", comment: "Refresh button"), systemImage: "arrow.clockwise")
                        }
                        Button {
                            UIPasteboard.general.string = viewModel.filteredLines.joined(separator: "\n")
                            HapticManager.notification(.success)
                        } label: {
                            Label(String(localized: "Copy Logs", comment: "Copy logs button"), systemImage: "doc.on.doc")
                        }
                        .disabled(viewModel.filteredLines.isEmpty)
                        Button {
                            viewModel.prepareExport()
                        } label: {
                            Label(String(localized: "Export Log (.log)", comment: "Export log action"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(viewModel.filteredLines.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .fileExporter(
                isPresented: Binding(
                    get: { viewModel.exportData != nil },
                    set: { if !$0 { viewModel.exportData = nil } }
                ),
                document: viewModel.exportData.map { DataFileDocument(data: $0) },
                contentType: .plainText,
                defaultFilename: viewModel.exportFilename
            ) { result in
                if case .failure(let error) = result {
                    viewModel.errorMessage = error.localizedDescription
                }
                viewModel.exportData = nil
            }
            .hostKeyConfirmation(
                decision: viewModel.pendingHostKey,
                onTrust: { decision in Task { await viewModel.trustHostKeyAndReconnect(decision) } },
                onReject: { viewModel.rejectHostKey() },
                onDismiss: { viewModel.pendingHostKey = nil }
            )
            .onAppear {
                viewModel.configure(modelContext: modelContext)
                Task { await viewModel.start() }
            }
            .onDisappear {
                viewModel.stop()
            }
        }
    }

    // MARK: - Subviews

    private var sourceControls: some View {
        VStack(spacing: 8) {
            Picker(String(localized: "Log Source", comment: "Log source picker"), selection: $viewModel.mode) {
                Text(String(localized: "File", comment: "Log file mode")).tag(LogTailMode.file)
                Text("journald").tag(LogTailMode.journald)
            }
            .pickerStyle(.segmented)
            .onChange(of: viewModel.mode) { _, _ in
                Task { await viewModel.applySourceAndReload() }
            }

            HStack(spacing: 8) {
                if viewModel.mode == .file {
                    TextField("/var/log/syslog", text: $viewModel.filePath)
                        .font(NexusTheme.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.go)
                        .onSubmit { Task { await viewModel.applySourceAndReload() } }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.card)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                    Menu {
                        ForEach(LogTailerParser.commonFilePresets, id: \.self) { preset in
                            Button(preset) {
                                viewModel.filePath = preset
                                Task { await viewModel.applySourceAndReload() }
                            }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .frame(width: 34, height: 34)
                            .background(palette.card)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                } else {
                    TextField("nginx.service", text: $viewModel.unitName)
                        .font(NexusTheme.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.go)
                        .onSubmit { Task { await viewModel.applySourceAndReload() } }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.card)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Button(String(localized: "Tail", comment: "Tail log button")) {
                    Task { await viewModel.applySourceAndReload() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(palette.muted)
            TextField(String(localized: "Filter log lines...", comment: "Log filter placeholder"), text: $viewModel.filterText)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            if !viewModel.filterText.isEmpty {
                Button { viewModel.filterText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var logContentView: some View {
        let visibleLines = viewModel.filteredLines
        if viewModel.isLoading && viewModel.lines.isEmpty {
            Spacer()
            ProgressView(String(localized: "Loading logs...", comment: "Loading logs message"))
            Spacer()
        } else if visibleLines.isEmpty {
            ContentUnavailableView(
                String(localized: "No logs available", comment: "Empty logs"),
                systemImage: "doc.text.magnifyingglass"
            )
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(visibleLines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(NexusTheme.mono(11))
                                .foregroundStyle(lineColor(for: line))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(12)
                }
                .background(palette.card)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .onChange(of: visibleLines.count) { _, count in
                    guard !viewModel.isPaused, count > 0 else { return }
                    proxy.scrollTo(count - 1, anchor: .bottom)
                }
            }
        }
    }

    private func lineColor(for line: String) -> Color {
        let lower = line.lowercased()
        if lower.contains("error") || lower.contains("fatal") || lower.contains("panic") || lower.contains("failed") {
            return palette.error
        }
        if lower.contains("warn") {
            return palette.connecting
        }
        return palette.primaryText
    }
}
