import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor
struct BackupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel: BackupViewModel?
    let onImport: @MainActor () -> Void

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        Group {
            if let viewModel {
                List {
                    Section {
                        Label(String(localized: "Export servers, quick commands and settings", comment: "Backup contents"), systemImage: "shippingbox")
                        Label(String(localized: "Passwords and private keys are never included", comment: "Backup secret exclusion"), systemImage: "lock.shield")
                            .foregroundStyle(palette.connected)
                        Label(String(localized: "Trusted host keys are not imported", comment: "Backup TOFU exclusion"), systemImage: "checkmark.shield")
                    } header: {
                        Text("Backup Contents")
                    }

                    Section {
                        Button {
                            viewModel.prepareExport()
                        } label: {
                            Label("Export Backup", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            viewModel.isImporting = true
                        } label: {
                            Label("Import Backup", systemImage: "square.and.arrow.down")
                        }
                    } header: {
                        Text("Actions")
                    } footer: {
                        Text("Existing records with the same UUID are updated. Stored credentials are preserved.")
                    }

                    if let status = viewModel.statusMessage {
                        Section { Text(status).foregroundStyle(palette.connected) }
                    }
                }
                .fileExporter(isPresented: Binding(get: { viewModel.isExporting }, set: { viewModel.isExporting = $0 }),
                              document: viewModel.exportData.map { DataFileDocument(data: $0) },
                              contentType: .data, defaultFilename: viewModel.exportFilename) { result in
                    if case .failure(let error) = result {
                        viewModel.errorMessage = String(localized: "Export failed", comment: "Backup export write error") + ": " + error.localizedDescription
                    }
                }
                .fileImporter(isPresented: Binding(get: { viewModel.isImporting }, set: { viewModel.isImporting = $0 }),
                              allowedContentTypes: [.data, .json]) { result in
                    switch result {
                    case .success(let url): viewModel.importBackup(from: url, completion: onImport)
                    case .failure(let error): viewModel.errorMessage = error.localizedDescription
                    }
                }
                .alert("Error", isPresented: Binding(get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } })) {
                    Button("OK") { viewModel.errorMessage = nil }
                } message: {
                    Text(viewModel.errorMessage ?? "")
                }
            } else {
                ProgressView("Loading...")
            }
        }
        .navigationTitle("Backup & Restore")
        .background(palette.surfaceCanvas)
        .onAppear {
            if viewModel == nil { viewModel = BackupViewModel(modelContext: modelContext) }
        }
    }
}
