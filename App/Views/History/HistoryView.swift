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
    @State private var expanded = false
    @State private var confirmUndo = false
    @State private var entries: [AuditEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
            Button {
                expanded.toggle()
                if expanded { Task { entries = await model.entries(of: batch) } }
            } label: {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.borderless)
            .help("Mostra i file")
            .accessibilityLabel(expanded ? "Nascondi i file di \(batch.title)" : "Mostra i file di \(batch.title)")
            switch batch.status {
            case .undone:
                Label("Ripristinato", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(OrderlyTheme.green)
                    .font(.callout)
            case .running:
                ProgressView().controlSize(.small)
            case _ where !batch.isRestorable:
                Label(batch.status == .failed ? "Non eseguito" : "Definitivo", systemImage: "lock")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .help(batch.status == .failed ? "Non è stato spostato nulla." : "Non c'è niente da ripristinare: eliminato in modo definitivo o già ripristinato.")
            default:
                Button {
                    confirmUndo = true
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Annulla e ripristina") }
                }
                .buttonStyle(.glass)
                .disabled(working)
            }
        }
        .padding(.vertical, 6)
        if expanded {
            EntryList(batch: batch, entries: entries, working: $working) {
                entries = await model.entries(of: batch)
            }
            .padding(.leading, 12)
        }
        }
        .confirmationDialog(
            "Riportare \(batch.restorableCount) elementi dov'erano?",
            isPresented: $confirmUndo
        ) {
            Button("Annulla e ripristina") {
                working = true
                Task {
                    await model.undo(batch)
                    if expanded { entries = await model.entries(of: batch) }
                    working = false
                }
            }
            Button("Lascia così", role: .cancel) {}
        } message: {
            Text("Se al loro posto c'è già un file con lo stesso nome, Orderly aggiunge un numero e non sovrascrive nulla.")
        }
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
        case .startup: OrderlyTheme.blue
        case .manual: OrderlyTheme.purple
        }
    }
}

/// Le singole voci di un'operazione: da dove a dove, esito, ripristino del singolo file.
private struct EntryList: View {
    let batch: AuditBatch
    let entries: [AuditEntry]
    @Binding var working: Bool
    let reload: () async -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if entries.isEmpty {
                Text("Caricamento…").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(entries.prefix(300)) { entry in
                HStack(spacing: 8) {
                    Image(systemName: icon(entry))
                        .foregroundStyle(color(entry))
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(filePath: entry.source).lastPathComponent)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(detail(entry))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if entry.isRestorable {
                        Button("Ripristina") {
                            working = true
                            Task {
                                await model.undo(batch, only: [entry.id])
                                await reload()
                                working = false
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(working)
                        .accessibilityLabel("Ripristina \(URL(filePath: entry.source).lastPathComponent)")
                    }
                }
            }
            if entries.count > 300 {
                Text("e altri \(entries.count - 300)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func display(_ path: String) -> String {
        OrganizerPlanner.displayPath(URL(filePath: path))
    }

    private func detail(_ entry: AuditEntry) -> String {
        if entry.outcome != .succeeded {
            return (entry.outcome == .skipped ? "Saltato" : "Non riuscito") + (entry.errorMessage.map { ": \($0)" } ?? "")
        }
        if entry.restored { return "Ripristinato in \(display(entry.source))" }
        if entry.purged { return "Eliminato dalla quarantena" }
        let from = display((entry.source as NSString).deletingLastPathComponent)
        switch entry.operation {
        case .trash: return "\(from) → Cestino"
        case .quarantine: return "\(from) → quarantena di Orderly"
        case .deletePermanently: return "\(from) → eliminato definitivamente"
        case .move, .rename: return "\(from) → \(entry.destination.map(display) ?? "?")"
        }
    }

    private func icon(_ entry: AuditEntry) -> String {
        if entry.outcome != .succeeded { return "exclamationmark.triangle" }
        if entry.restored { return "arrow.uturn.backward" }
        switch entry.operation {
        case .trash, .quarantine, .deletePermanently: return "trash"
        case .move: return "arrow.right"
        case .rename: return "pencil"
        }
    }

    private func color(_ entry: AuditEntry) -> Color {
        if entry.outcome != .succeeded { return OrderlyTheme.amber }
        if entry.restored { return OrderlyTheme.green }
        return .secondary
    }
}
