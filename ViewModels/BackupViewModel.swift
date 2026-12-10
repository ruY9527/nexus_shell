import Foundation
import SwiftData

@MainActor
@Observable
final class BackupViewModel {
    var isExporting = false
    var isImporting = false
    var exportData: Data?
    var exportFilename = "NexusShell-Backup.nxbackup"
    var statusMessage: String?
    var errorMessage: String?
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func prepareExport() {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<Server>(sortBy: [SortDescriptor(\.createdAt)]))
            let commands = try modelContext.fetch(FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)]))
            let rules = try modelContext.fetch(FetchDescriptor<PortForwardRule>(sortBy: [SortDescriptor(\.createdAt)]))
            exportData = try BackupService.export(servers: servers, quickCommands: commands, portForwardRules: rules)
            exportFilename = "NexusShell-\(Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))).nxbackup"
            isExporting = true
        } catch {
            AppLogger.database.error("Backup export failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to export backup", comment: "Backup export error") + ": " + error.localizedDescription
        }
    }

    func importBackup(from url: URL, completion: @escaping () -> Void) {
        isImporting = true
        defer { isImporting = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let summary = try BackupService.importBackup(from: data, modelContext: modelContext)
            statusMessage = String(localized: "Import complete: \(summary.insertedServers) servers added, \(summary.updatedServers) updated", comment: "Backup import result")
            completion()
        } catch {
            AppLogger.database.error("Backup import failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Failed to import backup", comment: "Backup import error") + ": " + error.localizedDescription
        }
    }
}
