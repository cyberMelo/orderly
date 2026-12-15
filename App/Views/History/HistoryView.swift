import CoreEngine
import SwiftUI

/// Cronologia & Ripristino: ogni batch eseguito, annullabile.
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.history.isEmpty {
                ContentUnavailableView(
                    "Nessuna operazione",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Qui vedrai tutto ciò che Orderly sposta o pulisce, con la possibilità di annullarlo.")
                )
            } else {
                List(model.history) { batch in
                    HistoryRow(batch: batch)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .task { await model.loadHistory() }
    }
}

private struct HistoryRow: View {
    let batch: AuditBatch
    @Environment(AppModel.self) private var model
    @State private var working = false
    @State private var confirmPurge = false

    var body: some View {
        HStack(spacing: 12) {
            Text(batch.module.displayName)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.18), in: .capsule)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(batch.title).font(.headline)
                Text("\(batch.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(batch.itemCount) elementi · \(ByteCountFormatter.string(fromByteCount: batch.totalBytes, countStyle: .file))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if batch.quarantinedCount > 0 {
                Button("Svuota quarantena (\(ByteCountFormatter.string(fromByteCount: batch.quarantinedBytes, countStyle: .file)))") {
                    confirmPurge = true
                }
                .buttonStyle(.glass)
                .disabled(working)
                .help("Elimina definitivamente i file di sistema che questa operazione ha messo da parte")
            }
            switch batch.status {
            case .undone:
                Label("Ripristinato", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(OrderlyTheme.green)
                    .font(.callout)
            case .running:
                ProgressView().controlSize(.small)
            default:
                Button {
                    working = true
                    Task {
                        await model.undo(batch)
                        working = false
                    }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Annulla e ripristina") }
                }
                .buttonStyle(.glass)
                .disabled(working)
            }
        }
        .padding(.vertical, 6)
        .confirmationDialog(
            "Eliminare definitivamente \(batch.quarantinedCount) elementi dalla quarantena?",
            isPresented: $confirmPurge
        ) {
            Button("Elimina definitivamente", role: .destructive) {
                working = true
                Task {
                    await model.purgeQuarantine(batch)
                    working = false
                }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Dopo non potrai più ripristinarli dalla Cronologia. macOS ti chiederà la password.")
        }
    }

    private var color: Color {
        switch batch.module {
        case .organizer, .duplicates: OrderlyTheme.amber
        case .cleaner: OrderlyTheme.green
        case .uninstaller, .orphans: OrderlyTheme.coral
        case .manual: OrderlyTheme.purple
        }
    }
}
