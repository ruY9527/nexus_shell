import SwiftUI
import SwiftData

// MARK: - Known Hosts 管理

@MainActor
struct KnownHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \KnownHost.lastSeenAt, order: .reverse) private var hosts: [KnownHost]

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        Group {
            if hosts.isEmpty {
                ContentUnavailableView(
                    "No trusted hosts yet",
                    systemImage: "checkmark.shield",
                    description: Text("Host keys are remembered on first connection.")
                )
            } else {
                List {
                    ForEach(hosts) { host in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Image(systemName: "server.rack").foregroundStyle(palette.brandAccent)
                                Text("\(host.host):\(host.port)")
                                    .font(NexusTheme.mono(13, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                            }
                            Text(host.fingerprint)
                                .font(NexusTheme.mono(10))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.vertical, 3)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                modelContext.delete(host)
                                do { try modelContext.save() }
                                catch { AppLogger.database.error("Failed to delete known host: \(error.localizedDescription)") }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Known Hosts")
        .background(palette.surfaceCanvas)
    }
}
