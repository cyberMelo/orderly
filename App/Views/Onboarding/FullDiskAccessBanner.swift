import SwiftUI

/// Banner che guida all'attivazione dell'Accesso completo al disco.
struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.shield")
                .font(.title)
                .foregroundStyle(OrderlyTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Serve l'Accesso completo al disco")
                    .font(.headline)
                Text("Senza questo permesso Orderly non vede tutte le cache e i residui delle app. Attivalo in Impostazioni di Sistema, poi torna qui.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Apri Impostazioni") { model.openFullDiskAccessSettings() }
                .buttonStyle(.glassProminent)
            Button("Ricontrolla") { model.refreshFullDiskAccess() }
                .buttonStyle(.glass)
        }
        .orderlyCard()
    }
}
