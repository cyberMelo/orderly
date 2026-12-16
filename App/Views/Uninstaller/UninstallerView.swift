import AppKit
import CoreEngine
import SwiftUI

struct UninstallerView: View {
    @Environment(AppModel.self) private var appModel
    /// Il modello vive in AppModel: cambiando sezione risultati e selezioni restano.
    private var model: UninstallerModel { appModel.uninstaller }

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.tab {
            case .apps: InstalledAppsPane(model: model)
            case .orphans: OrphansPane(model: model)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Vista", selection: $model.tab) {
                    Text("App installate").tag(UninstallerModel.Tab.apps)
                    Text(model.orphans.isEmpty ? "Residui orfani" : "Residui orfani (\(model.orphans.count))")
                        .tag(UninstallerModel.Tab.orphans)
                }
                .pickerStyle(.segmented)
            }
        }
        .task { await model.scanApps() }
        .onChange(of: model.tab) { _, tab in
            if tab == .orphans, model.orphans.isEmpty { Task { await model.scanOrphans() } }
        }
        .sheet(item: $model.pendingPlan) { plan in
            ConfirmationSheet(
                plan: plan,
                confirmTitle: plan.module == .uninstaller ? "Disinstalla" : "Rimuovi residui",
                destructive: true
            ) {
                Task { await model.confirm(plan, using: appModel) }
            }
        }
        .alert("Impossibile procedere", isPresented: Binding(get: { model.planError != nil }, set: { if !$0 { model.planError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.planError ?? "")
        }
    }
}

// MARK: - App installate

private struct InstalledAppsPane: View {
    @Bindable var model: UninstallerModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("Cerca app", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .padding(12)
                if model.isScanningApps && model.apps.isEmpty {
                    ProgressView("Cerco le app…").frame(maxHeight: .infinity)
                } else {
                    List(model.filteredApps, selection: Binding(get: { model.selectedAppID }, set: { id in
                        model.select(model.apps.first { $0.id == id })
                    })) { app in
                        AppRow(app: app).tag(app.id)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(width: 280)
            Divider()
            if let app = model.selectedApp {
                AppDetail(app: app, model: model)
            } else {
                ContentUnavailableView("Scegli un'app", systemImage: "app.dashed")
            }
        }
    }
}

private struct AppRow: View {
    let app: InstalledApp

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.title).lineLimit(1)
                Text(app.lastUsedDate.map { "Usata \($0.formatted(.relative(presentation: .named)))" } ?? "Mai usata di recente")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: app.sizeInBytes, countStyle: .file))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct AppDetail: View {
    let app: InstalledApp
    @Bindable var model: UninstallerModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if model.isScanningLeftovers {
                        ProgressView("Cerco i file collegati…")
                    } else if model.leftovers.isEmpty {
                        Label("Nessun file collegato trovato fuori dall'app.", systemImage: "checkmark.seal")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("File collegati").font(.headline)
                            ForEach(model.leftovers) { leftover in
                                LeftoverRow(leftover: leftover, isOn: Binding(
                                    get: { model.selectedLeftovers.contains(leftover.id) },
                                    set: { on in
                                        if on { model.selectedLeftovers.insert(leftover.id) } else { model.selectedLeftovers.remove(leftover.id) }
                                    }
                                ))
                            }
                        }
                        .orderlyCard()
                    }
                }
                .padding(24)
            }
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.title).font(.title2.bold())
                Text("Versione \(app.version ?? "–")").foregroundStyle(.secondary)
                Text(app.bundleIdentifier)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            if model.isRunning {
                Text("In esecuzione · verrà chiusa")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(OrderlyTheme.amber.opacity(0.18), in: .capsule)
                    .foregroundStyle(OrderlyTheme.amber)
            }
        }
        .orderlyCard()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Da rimuovere: \(ByteCountFormatter.string(fromByteCount: model.selectedBytes, countStyle: .file))")
                    .font(.headline)
                    .monospacedDigit()
                if model.selectionNeedsPassword {
                    Label("Alcuni file di sistema richiedono la password", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Disinstalla completamente") { model.prepareUninstall() }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.coral)
                .disabled(model.isScanningLeftovers)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}

private struct LeftoverRow: View {
    let leftover: Leftover
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 2) {
                Text(leftover.url.path(percentEncoded: false))
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(leftover.reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if leftover.requiresAdmin {
                Label("Richiede password", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(OrderlyTheme.amber)
            }
            Text(ByteCountFormatter.string(fromByteCount: leftover.sizeInBytes, countStyle: .file))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([leftover.url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Mostra nel Finder")
        }
    }
}

// MARK: - Residui orfani

private struct OrphansPane: View {
    @Bindable var model: UninstallerModel

    var body: some View {
        VStack(spacing: 0) {
            if model.isScanningOrphans {
                ProgressView("Cerco i residui di app già rimosse…").frame(maxHeight: .infinity)
            } else if model.orphans.isEmpty {
                ContentUnavailableView("Nessun residuo trovato", systemImage: "checkmark.seal",
                                       description: Text("Non ci sono cartelle o preferenze di app che non risultano più installate."))
            } else {
                List(model.orphans) { group in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { model.selectedOrphans.contains(group.id) },
                            set: { on in
                                if on { model.selectedOrphans.insert(group.id) } else { model.selectedOrphans.remove(group.id) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(group.bundleIdentifier).font(.system(.body, design: .monospaced))
                                if group.confidence == .medium {
                                    Text("Controlla prima")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(OrderlyTheme.amber.opacity(0.18), in: .capsule)
                                        .foregroundStyle(OrderlyTheme.amber)
                                        .help("Lo stesso sviluppatore ha altre app installate")
                                }
                            }
                            ForEach(group.items) { item in
                                Text(item.url.path(percentEncoded: false))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: group.sizeInBytes, countStyle: .file))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .scrollContentBackground(.hidden)
            }
            HStack {
                Text("Selezionati: \(ByteCountFormatter.string(fromByteCount: model.selectedOrphanBytes, countStyle: .file))")
                    .font(.headline)
                    .monospacedDigit()
                Spacer()
                Button("Aggiorna") { Task { await model.scanOrphans() } }
                    .buttonStyle(.glass)
                Button("Rimuovi residui selezionati") { model.prepareOrphanRemoval() }
                    .buttonStyle(.glassProminent)
                    .tint(OrderlyTheme.coral)
                    .disabled(model.selectedOrphans.isEmpty)
            }
            .padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
            .padding(12)
        }
    }
}
