import AppKit
import CoreEngine
import SwiftUI

/// Icona di Orderly nella barra dei menu, con un piccolo indicatore di stato.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.watch.isActive ? "square.stack.3d.up.fill" : "square.stack.3d.up")
            .task {
                model.openMainWindow = { openWindow(id: "main") }
                await model.start()
            }
            .accessibilityLabel(model.watch.isActive ? "Orderly, monitoraggio attivo" : "Orderly")
    }
}

/// Popover compatto della barra dei menu: riepilogo e scorciatoie verso le sezioni.
/// Le azioni aprono sempre l'anteprima: nessun file viene toccato da qui senza conferma.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var watch = model.watch
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(OrderlyTheme.blue.gradient)
                    .accessibilityHidden(true)
                Text("Orderly").font(.headline)
                Spacer()
                Circle()
                    .fill(model.watch.isActive ? OrderlyTheme.green : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(model.watch.isActive ? "Monitoraggio attivo" : "Monitoraggio spento")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Tolti questa settimana (Cestino incluso)").font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: model.freedThisWeek, countStyle: .file))
                    .font(.title2.bold())
                    .monospacedDigit()
            }

            VStack(alignment: .leading, spacing: 4) {
                summary("folder.badge.gearshape", OrderlyTheme.amber,
                        model.filesToOrganize == 1 ? "1 file da sistemare" : "\(model.filesToOrganize) file da sistemare")
                summary("sparkles", OrderlyTheme.green,
                        "\(ByteCountFormatter.string(fromByteCount: model.recommendedCleanupBytes, countStyle: .file)) sicuri da liberare")
                summary("trash.square", OrderlyTheme.coral,
                        model.orphanCount == 1 ? "1 residuo di app rimosse" : "\(model.orphanCount) residui di app rimosse")
            }

            HStack(spacing: 8) {
                Button {
                    show(.organizer)
                } label: {
                    Label("Ordina Download", systemImage: "folder.badge.gearshape")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.amber)
                Button {
                    show(.cleaner)
                } label: {
                    Label("Pulizia Rapida", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.green)
            }
            .controlSize(.large)

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $watch.watchDownloads) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Monitoraggio Download")
                        Text("Ordina da solo con le regole attive. Mai nel Cestino.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $watch.watchTrash) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Rileva app cestinate")
                        Text("Ti avvisa dei file rimasti dopo aver cestinato un'app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Apri Orderly all'accesso", isOn: $watch.openAtLogin)
                if let problem = model.watch.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(OrderlyTheme.amber)
                }
            }
            .toggleStyle(.switch)

            Divider()
            HStack {
                Button("Apri Orderly") { show(model.selection ?? .overview) }
                Spacer()
                SettingsLink { Text("Impostazioni…") }
                Button("Esci") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 320)
    }

    private func summary(_ icon: String, _ color: Color, _ text: String) -> some View {
        Label {
            Text(text).monospacedDigit()
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .font(.callout)
    }

    /// Apre (o porta davanti) la finestra principale sulla sezione indicata.
    private func show(_ section: SidebarSection) {
        model.selection = section
        openWindow(id: "main")
        NSApp.activate()
    }
}
