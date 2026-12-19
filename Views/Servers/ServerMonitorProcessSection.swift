import SwiftUI
import UIKit

/// Top 进程列表、排序/过滤及受控信号操作（含 PID <= 1 拦截与二次确认）。
@MainActor
struct ServerMonitorProcessSection: View {
    @Bindable var viewModel: ServerMonitorViewModel
    let palette: NexusTheme.Palette

    @State private var pendingSignal: PendingSignalRequest?

    private struct PendingSignalRequest: Identifiable {
        let process: ProcessInfoItem
        let signal: ProcessSignal
        var id: String { "\(process.pid)-\(signal.rawValue)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.brandAccent)
                Text(String(localized: "Top Processes", comment: "Monitor top processes title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Picker(String(localized: "Sort", comment: "Process sort picker"), selection: $viewModel.processSortKey) {
                    Text("CPU").tag(ProcessSortKey.cpu)
                    Text(String(localized: "Memory", comment: "Sort by memory")).tag(ProcessSortKey.memory)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.muted)
                    .font(.caption)
                TextField(String(localized: "Filter by name, user, or PID", comment: "Process filter placeholder"), text: $viewModel.processFilter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.subheadline)
                if !viewModel.processFilter.isEmpty {
                    Button {
                        viewModel.processFilter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(palette.elevated)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            let processes = viewModel.filteredProcesses
            if processes.isEmpty {
                Text(String(localized: "No matching processes", comment: "Empty process list"))
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(processes.enumerated()), id: \.element.id) { index, process in
                        processRow(process)
                        if index < processes.count - 1 {
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: NexusTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: NexusTheme.Radius.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.5)
        }
        .alert(
            Text(signalAlertTitle),
            isPresented: Binding(
                get: { pendingSignal != nil },
                set: { if !$0 { pendingSignal = nil } }
            ),
            presenting: pendingSignal
        ) { request in
            Button(role: request.signal == .kill ? .destructive : nil) {
                pendingSignal = nil
                Task { await viewModel.sendSignal(request.signal, to: request.process) }
            } label: {
                Text(String(localized: "Send \(request.signal.signalName)", comment: "Confirm send signal"))
            }
            Button(role: .cancel) {
                pendingSignal = nil
            } label: {
                Text(String(localized: "Cancel", comment: "Cancel button"))
            }
        } message: { request in
            Text(signalAlertMessage(request))
        }
    }

    private func processRow(_ process: ProcessInfoItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(String(process.pid))
                        .font(NexusTheme.mono(11, weight: .semibold))
                        .foregroundStyle(palette.brandAccent)
                    Text(process.user)
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f%%", process.cpuPercent))
                        .font(NexusTheme.mono(11, weight: .semibold))
                        .foregroundStyle(process.cpuPercent >= 50 ? palette.connecting : palette.primaryText)
                    Text(ServerMonitorParser.formatByteCount(bytes: process.rssKB * 1024))
                        .font(NexusTheme.mono(11))
                        .foregroundStyle(palette.secondaryText)
                        .frame(minWidth: 54, alignment: .trailing)
                }
                Text(process.command)
                    .font(NexusTheme.mono(11))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
            }

            Menu {
                Button {
                    UIPasteboard.general.string = String(process.pid)
                    HapticManager.notification(.success)
                } label: {
                    Label(String(localized: "Copy PID", comment: "Copy PID action"), systemImage: "number")
                }

                Button {
                    UIPasteboard.general.string = process.command
                    HapticManager.notification(.success)
                } label: {
                    Label(String(localized: "Copy Command", comment: "Copy command action"), systemImage: "doc.on.doc")
                }

                Divider()

                Button {
                    pendingSignal = PendingSignalRequest(process: process, signal: .hup)
                } label: {
                    Label(String(localized: "Reload (SIGHUP)", comment: "Send SIGHUP"), systemImage: "arrow.clockwise")
                }
                .disabled(process.pid <= 1 || viewModel.isSendingSignal)

                Button {
                    pendingSignal = PendingSignalRequest(process: process, signal: .term)
                } label: {
                    Label(String(localized: "Terminate (SIGTERM)", comment: "Send SIGTERM"), systemImage: "stop.circle")
                }
                .disabled(process.pid <= 1 || viewModel.isSendingSignal)

                Button(role: .destructive) {
                    pendingSignal = PendingSignalRequest(process: process, signal: .kill)
                } label: {
                    Label(String(localized: "Force Kill (SIGKILL)", comment: "Send SIGKILL"), systemImage: "xmark.octagon")
                }
                .disabled(process.pid <= 1 || viewModel.isSendingSignal)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Process Actions", comment: "Process menu label"))
        }
        .padding(.vertical, 8)
    }

    private var signalAlertTitle: String {
        guard let request = pendingSignal else { return "" }
        return String(localized: "Send \(request.signal.signalName)?", comment: "Signal confirmation title")
    }

    private func signalAlertMessage(_ request: PendingSignalRequest) -> String {
        let meaning: String
        switch request.signal {
        case .hup:
            meaning = String(localized: "This asks the process to reload its configuration.", comment: "SIGHUP meaning")
        case .term:
            meaning = String(localized: "This asks the process to exit gracefully.", comment: "SIGTERM meaning")
        case .kill:
            meaning = String(localized: "This forcibly terminates the process immediately and may cause data loss.", comment: "SIGKILL meaning")
        }
        return "\(request.process.command) (PID \(request.process.pid))\n\(meaning)"
    }
}
