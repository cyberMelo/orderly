import CoreEngine
import SwiftUI

/// Sheet di conferma riutilizzabile: riepilogo, percorsi coinvolti, Annulla / Conferma.
struct ConfirmationSheet: View {
    let plan: ExecutionPlan
    let confirmTitle: String
    var destructive = false
    /// Nota in fondo; se assente si usa quella standard su Cestino e quarantena.
    var note: String? = nil
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(plan.title).font(.title2.bold())
            Text("\(plan.items.count) elementi · \(ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file))")
                .monospacedDigit()
                .foregroundStyle(.secondary)

            List(plan.items) { item in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.source.path(percentEncoded: false))
                            .font(.system(.callout, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let destination = item.plannedDestination {
                            Text("→ " + OrganizerPlanner.displayPath(destination))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(OrderlyTheme.amber)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if plan.module == .organizer {
                            Text("→ Cestino")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(OrderlyTheme.coral)
                        }
                        Text(item.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.requiresAdmin {
                        Label("Richiede password", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(OrderlyTheme.amber)
                    }
                    Text(ByteCountFormatter.string(fromByteCount: item.sizeInBytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 220)

            Label(
                note ?? (plan.requiresAdmin
                    ? "Tutto è ripristinabile dalla Cronologia. I file di sistema vanno nella quarantena di Orderly e macOS ti chiederà la password."
                    : "Tutto passa prima nel Cestino ed è ripristinabile dalla Cronologia."),
                systemImage: "arrow.uturn.backward.circle"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, role: destructive ? .destructive : nil) {
                    onConfirm()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .tint(destructive ? OrderlyTheme.coral : OrderlyTheme.blue)
            }
        }
        .padding(24)
        .frame(width: 620, height: 520)
    }
}
