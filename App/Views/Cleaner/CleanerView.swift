import AppKit
import CoreEngine
import SwiftUI

struct CleanerView: View {
    @Environment(AppModel.self) private var appModel
    /// Il modello vive in AppModel: cambiando sezione risultati e selezioni restano.
    private var model: CleanerModel { appModel.cleaner }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if model.isScanning && model.results.isEmpty {
                VStack(spacing: 12) {
                    ProgressView("Calcolo dello spazio recuperabile…")
                    Button("Annulla") { model.cancelScan() }.buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(CleanerCategory.allCases, id: \.self) { category in
                            CategorySection(category: category, model: model)
                        }
                        if !model.snapshots.isEmpty {
                            SnapshotSection(model: model)
                        }
                    }
                    .padding(24)
                }
                footer
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Seleziona solo consigliati") { model.selectRecommended() }
                    .disabled(model.isScanning)
                Button {
                    model.scan()
                } label: {
                    Label("Scansiona", systemImage: "arrow.clockwise")
                }
                .disabled(model.isScanning)
            }
        }
        .task { if model.results.isEmpty { model.scan() } }
        .sheet(item: $model.pendingPlan) { plan in
            ConfirmationSheet(plan: plan, confirmTitle: "Sposta nel Cestino") {
                Task { await model.confirm(plan, using: appModel) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Spazio da liberare").font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: model.selectedBytes, countStyle: .file))
                    .font(.title2.bold())
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.default, value: model.selectedBytes)
            }
            if model.isScanning { ProgressView().controlSize(.small) }
            Spacer()
            Button("Sposta nel Cestino") { model.prepare() }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.green)
                .disabled(model.selectedBytes == 0 || model.isScanning)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}

private struct CategorySection: View {
    let category: CleanerCategory
    @Bindable var model: CleanerModel

    var body: some View {
        let results = model.results(in: category)
        if !results.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(category.title).font(.title3.bold())
                    Text(category.badge)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.18), in: .capsule)
                        .foregroundStyle(color)
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(results) { result in
                        TargetRow(result: result, model: model)
                        if result.id != results.last?.id { Divider() }
                    }
                }
                .orderlyCard()
            }
        }
    }

    private var color: Color {
        switch category {
        case .safe: OrderlyTheme.green
        case .moderate: OrderlyTheme.amber
        case .developer: OrderlyTheme.blue
        }
    }

    private var subtitle: String {
        switch category {
        case .safe: "File che macOS e le app ricreano da soli. Puoi toglierli senza pensieri."
        case .moderate: "Più spazio, ma controlla prima cosa stai togliendo."
        case .developer: "Cache e risultati di compilazione degli strumenti di sviluppo."
        }
    }
}

private struct TargetRow: View {
    let result: CleanerResult
    @Bindable var model: CleanerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle("", isOn: Binding(get: { model.selected.contains(result.id) }, set: { _ in model.toggle(result.id) }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .accessibilityLabel(result.target.title)
                    .disabled(result.items.isEmpty)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.target.title).font(.headline)
                    Text(result.target.displayPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(result.target.note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(result.items.isEmpty ? "Niente da pulire" : ByteCountFormatter.string(fromByteCount: result.sizeInBytes, countStyle: .file))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(result.items.isEmpty ? .tertiary : .primary)
                if !result.items.isEmpty {
                    Button {
                        if model.expanded.contains(result.id) { model.expanded.remove(result.id) } else { model.expanded.insert(result.id) }
                    } label: {
                        Image(systemName: model.expanded.contains(result.id) ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .help("Mostra gli elementi")
                }
            }
            if model.expanded.contains(result.id) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.items.prefix(200)) { item in
                        HStack(spacing: 8) {
                            // La spunta del file vale solo se la voce è selezionata; spuntare un file seleziona la voce.
                            Toggle("", isOn: Binding(
                                get: { model.selected.contains(result.id) && !model.excludedItems.contains(item.url) },
                                set: { on in
                                    if on {
                                        model.excludedItems.remove(item.url)
                                        if !model.selected.contains(result.id) {
                                            model.selected.insert(result.id)
                                            // Selezionando la voce da un file, gli altri file restano esclusi.
                                            for other in result.items where other.url != item.url { model.excludedItems.insert(other.url) }
                                        }
                                    } else {
                                        model.excludedItems.insert(item.url)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(item.url.lastPathComponent)
                            Text(item.url.lastPathComponent)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if let date = item.lastModified {
                                Text(date, format: .dateTime.day().month().year())
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(ByteCountFormatter.string(fromByteCount: item.sizeInBytes, countStyle: .file))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            } label: {
                                Image(systemName: "magnifyingglass")
                            }
                            .buttonStyle(.borderless)
                            .help("Mostra nel Finder")
                        }
                    }
                    if result.items.count > 200 {
                        Text("e altri \(result.items.count - 200) elementi").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 30)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct SnapshotSection: View {
    @Bindable var model: CleanerModel
    @Environment(AppModel.self) private var appModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Snapshot locali di Time Machine").font(.title3.bold())
                Text("Controlla prima")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(OrderlyTheme.amber.opacity(0.18), in: .capsule)
                    .foregroundStyle(OrderlyTheme.amber)
            }
            Text("macOS li elimina da solo quando serve spazio. Toglierli libera spazio subito, ma è definitivo e serve la password.")
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.snapshots) { snapshot in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { model.selectedSnapshots.contains(snapshot.id) },
                            set: { on in if on { model.selectedSnapshots.insert(snapshot.id) } else { model.selectedSnapshots.remove(snapshot.id) } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        if let date = snapshot.date {
                            Text(date, format: .dateTime.day().month().year().hour().minute())
                        } else {
                            Text(snapshot.dateToken)
                        }
                        Spacer()
                        Text(snapshot.name)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Elimina snapshot selezionati") { model.confirmSnapshots = true }
                        .buttonStyle(.glass)
                        .disabled(model.selectedSnapshots.isEmpty)
                }
            }
            .orderlyCard()
        }
        .confirmationDialog("Eliminare \(model.selectedSnapshots.count) snapshot?", isPresented: $model.confirmSnapshots) {
            Button("Elimina definitivamente", role: .destructive) {
                Task { await model.deleteSelectedSnapshots(using: appModel) }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Non potrai ripristinarli. macOS ti chiederà la password.")
        }
    }
}
