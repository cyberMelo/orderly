import CoreEngine
import SwiftUI

struct StartupView: View {
    @Environment(AppModel.self) private var appModel
    private var model: StartupModel { appModel.startup }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if model.isScanning && model.items.isEmpty {
                ProgressView("Cerco i programmi che partono da soli…").frame(maxHeight: .infinity)
            } else {
                List {
                    Section {
                        LoginItemsCard(model: model)
                    }
                    if model.disableable.isEmpty {
                        Section("Programmi che partono da soli") {
                            Text("Nessun programma di terze parti si avvia da solo.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section {
                            ForEach(model.disableable) { item in
                                StartupRow(item: item, model: model)
                            }
                        } header: {
                            Text("Programmi che partono da soli (\(model.disableable.count))")
                        } footer: {
                            Text("Disattivare non disinstalla nulla: il file che dice a macOS di avviare il programma va nel Cestino (quelli di sistema nella quarantena) e lo rimetti al suo posto dalla Cronologia. L'effetto vale dal prossimo accesso. Alcune app, se le riapri, lo ricreano.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !model.appManaged.isEmpty {
                        Section {
                            ForEach(model.appManaged) { item in
                                StartupRow(item: item, model: model)
                            }
                        } header: {
                            Text("Dentro le app (\(model.appManaged.count))")
                        } footer: {
                            Text("Questi li gestisce macOS: si spengono da Impostazioni › Elementi di login, oppure disinstallando l'app.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            ActionBar(model: model) { model.prepareDisable() }
        }
        .task { if model.items.isEmpty { await model.scan() } }
        .sheet(item: $model.pendingPlan) { plan in
            ConfirmationSheet(
                plan: plan,
                confirmTitle: "Disattiva",
                note: plan.requiresAdmin
                    ? "I file di sistema vanno nella quarantena di Orderly (serve la password), gli altri nel Cestino. Tutto si ripristina dalla Cronologia. I programmi già in esecuzione si fermano al prossimo riavvio."
                    : "I file vanno nel Cestino e si ripristinano dalla Cronologia. I programmi già in esecuzione si fermano al prossimo accesso."
            ) {
                Task { await model.confirm(plan, using: appModel) }
            }
        }
    }
}

private struct LoginItemsCard: View {
    let model: StartupModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.badge.key")
                .font(.title2)
                .foregroundStyle(OrderlyTheme.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("App che si aprono all'accesso").font(.headline)
                Text("Le app aggiunte in \"Apri all'accesso\" (es. Spotify, Dropbox) le gestisce macOS: Orderly non può spegnerle, ma ti porta dove si fa con un clic.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Apri Elementi di login") { model.openLoginItemsSettings() }
                .buttonStyle(.glass)
        }
        .padding(.vertical, 6)
    }
}

private struct StartupRow: View {
    let item: StartupItem
    let model: StartupModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if item.canDisable {
                Toggle("Seleziona \(item.title)", isOn: Binding(
                    get: { model.selected.contains(item.id) },
                    set: { model.toggle(item, $0) }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).font(.body.weight(.medium))
                    if item.isLeftover { tag("Programma mancante", OrderlyTheme.green, help: "Il programma non esiste più: è un residuo, si può togliere senza problemi.") }
                    if item.kind == .systemDaemon { tag("Sistema", OrderlyTheme.coral, help: "Servizi come driver, VPN o antivirus: disattivali solo se sai a cosa servono.") }
                    if item.isRunning == true { tag("In esecuzione", OrderlyTheme.blue, help: "Il programma è attivo adesso.") }
                    if item.isUnreadable { tag("Non leggibile", .secondary, help: "Il file è leggibile solo dall'amministratore: Orderly non sa cosa avvia.") }
                    if item.disabledInPlist { tag("Già spento", .secondary, help: "Il file stesso dice a macOS di non avviarlo.") }
                }
                Text(item.label)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                if let program = item.program {
                    Text(program)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(item.schedule.displayName).font(.callout)
                Text(item.kind.displayName).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                model.reveal(item)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Mostra nel Finder")
            .accessibilityLabel("Mostra \(item.title) nel Finder")
        }
        .padding(.vertical, 4)
    }

    private func tag(_ text: String, _ color: Color, help: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: .capsule)
            .foregroundStyle(color)
            .help(help)
    }
}

private struct ActionBar: View {
    let model: StartupModel
    let onDisable: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Selezionati: \(model.selected.count)")
                    .font(.headline)
                    .monospacedDigit()
                if model.selectionNeedsPassword {
                    Text("Serve la password per quelli di sistema").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !model.leftovers.isEmpty {
                Button("Seleziona i residui (\(model.leftovers.count))") {
                    for item in model.leftovers { model.toggle(item, true) }
                }
                .buttonStyle(.glass)
            }
            Button("Aggiorna") { Task { await model.scan() } }
                .buttonStyle(.glass)
                .disabled(model.isScanning)
            Button("Disattiva selezionati", action: onDisable)
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.blue)
                .disabled(model.selected.isEmpty)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}
