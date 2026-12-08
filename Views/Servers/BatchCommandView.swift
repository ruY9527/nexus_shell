import SwiftUI
import SwiftData

@MainActor
struct BatchCommandView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let servers: [Server]
    @State private var viewModel: BatchCommandViewModel?
    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    List {
                        Section {
                            ForEach(servers) { server in
                                Button {
                                    viewModel.toggle(server)
                                } label: {
                                    HStack {
                                        Image(systemName: viewModel.selectedServerIDs.contains(server.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(viewModel.selectedServerIDs.contains(server.id) ? palette.connected : palette.muted)
                                        VStack(alignment: .leading) {
                                            Text(server.name).foregroundStyle(palette.primaryText)
                                            Text(server.displayAddress).font(.caption).foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                }
                                .accessibilityLabel(server.name)
                                .accessibilityValue(viewModel.selectedServerIDs.contains(server.id) ? String(localized: "Selected") : String(localized: "Not selected"))
                            }
                        } header: {
                            Text("Target Servers")
                        }

                        Section {
                            TextEditor(text: Binding(get: { viewModel.command }, set: { viewModel.command = $0 }))
                                .font(NexusTheme.mono(13))
                                .frame(minHeight: 90)
                                .scrollContentBackground(.hidden)
                                .accessibilityLabel(String(localized: "Command to run on all selected servers"))
                        } header: {
                            Text("Command")
                        } footer: {
                            Text("Runs concurrently on at most 5 servers. Host keys must already be trusted.")
                        }

                        Section {
                            Button {
                                Task { await viewModel.run(servers: servers) }
                            } label: {
                                HStack {
                                    if viewModel.isRunning { ProgressView() }
                                    Label(viewModel.isRunning ? String(localized: "Running...") : String(localized: "Run Batch Command"), systemImage: "play.fill")
                                }
                            }
                            .disabled(viewModel.isRunning || viewModel.selectedServerIDs.isEmpty || viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !viewModel.results.isEmpty {
                            Section("Results") {
                                ForEach(viewModel.results) { result in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                                .foregroundStyle(result.succeeded ? palette.connected : palette.error)
                                            Text(result.serverName).font(.headline)
                                            Spacer()
                                            Text(result.duration, format: .number.precision(.fractionLength(2)))
                                                .font(.caption).foregroundStyle(palette.secondaryText)
                                        }
                                        if let error = result.error {
                                            Text(error).font(.caption).foregroundStyle(palette.error)
                                        } else {
                                            Text(result.output.isEmpty ? String(localized: "No output") : result.output)
                                                .font(NexusTheme.mono(11))
                                                .foregroundStyle(palette.primaryText)
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                } else { ProgressView("Loading...") }
            }
            .navigationTitle("Batch Command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .alert("Error", isPresented: Binding(get: { viewModel?.errorMessage != nil }, set: { if !$0 { viewModel?.errorMessage = nil } })) {
                Button("OK") { viewModel?.errorMessage = nil }
            } message: { Text(viewModel?.errorMessage ?? "") }
            .onAppear { if viewModel == nil { viewModel = BatchCommandViewModel(modelContext: modelContext) } }
        }
    }
}
