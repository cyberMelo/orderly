import AppKit
import CoreEngine
import SwiftUI

struct OrganizerView: View {
    @Environment(AppModel.self) private var appModel
    /// Il modello vive in AppModel: cambiando sezione risultati e selezioni restano.
    private var model: OrganizerModel { appModel.organizer }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let error = model.rulesError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(OrderlyTheme.amber)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .orderlyCard()
                    .padding([.horizontal, .top], 20)
            }
            switch model.tab {
            case .preview: PreviewTab(model: model)
            case .rules: RulesTab(model: model)
            case .duplicates: DuplicatesTab(model: model)
            case .large: LargeFilesTab(model: model)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Vista", selection: $model.tab) {
                    ForEach(OrganizerModel.Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        .task {
            if !model.rulesLoaded {
                model.loadRules()
                model.scan()
            }
        }
        .sheet(item: $model.pendingPlan) { plan in
            ConfirmationSheet(plan: plan, confirmTitle: plan.items.contains { $0.action == .trash } ? "Sposta nel Cestino" : "Ordina \(plan.items.count) file",
                              note: "Ogni spostamento è registrato e annullabile dalla Cronologia. I file da eliminare vanno nel Cestino.") {
                Task { await model.confirm(plan, using: appModel) }
            }
        }
        .sheet(item: $model.pendingDuplicatesPlan) { plan in
            ConfirmationSheet(plan: plan, confirmTitle: "Sposta nel Cestino",
                              note: "Le copie vanno nel Cestino e sono ripristinabili dalla Cronologia. Se Scrivania e Documenti sono su iCloud, una copia cestinata sparisce anche dagli altri tuoi dispositivi.") {
                Task { await model.confirmDuplicates(plan, using: appModel) }
            }
        }
        .alert(
            "\(model.trashWarning.count) file da cestinare si potrebbero ordinare",
            isPresented: Binding(get: { !model.trashWarning.isEmpty }, set: { if !$0 { model.trashWarning = [] } })
        ) {
            Button("Ordinali invece") { model.organizeInsteadOfTrashing() }
            Button("Togli dalla selezione") { model.dropWarnedFiles() }
            Button("Cestina comunque", role: .destructive) { model.trashAnyway() }
            Button("Annulla", role: .cancel) { model.trashWarning = [] }
        } message: {
            Text(trashWarningMessage)
        }
        .sheet(item: $model.pendingLargePlan) { plan in
            ConfirmationSheet(plan: plan, confirmTitle: "Sposta nel Cestino",
                              note: "I file vanno nel Cestino e si ripristinano dalla Cronologia. Lo spazio si libera solo svuotando il Cestino.") {
                Task { await model.confirmLarge(plan, using: appModel) }
            }
        }
        .sheet(item: $model.editingRule) { rule in
            RuleEditorSheet(rule: rule) { model.save($0) }
        }
    }
}

extension OrganizerView {
    /// Elenco breve dei file a rischio, raggruppati per la regola che li ordinerebbe.
    var trashWarningMessage: String {
        let lines = model.trashWarning.prefix(8).map { proposal in
            let rule = model.alternatives(to: proposal).first { $0.outcome != .trash }?.ruleNames.first ?? "un'altra regola"
            return "• \(proposal.file.name) (\(rule))"
        }
        var message = "Sono vecchi, ma corrispondono anche ad altre regole, per esempio fatture o screenshot:\n" + lines.joined(separator: "\n")
        if model.trashWarning.count > 8 { message += "\n…e altri \(model.trashWarning.count - 8)" }
        return message
    }
}

// MARK: - Anteprima

private struct PreviewTab: View {
    @Bindable var model: OrganizerModel

    var body: some View {
        VStack(spacing: 0) {
            if model.isScanning && model.preview.proposals.isEmpty {
                ProgressView("Applico le regole…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.preview.proposals.isEmpty {
                ContentUnavailableView {
                    Label("Tutto in ordine", systemImage: "checkmark.seal")
                } description: {
                    Text("Nessun file delle cartelle controllate corrisponde alle regole attive.")
                } actions: {
                    Button("Controlla di nuovo") { model.scan() }.buttonStyle(.glass)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        explanation
                        ForEach(model.proposalsByRule) { group in
                            RuleGroupSection(rule: group.rule, name: group.name, proposals: group.proposals, model: model)
                        }
                        if !model.preview.skipped.isEmpty {
                            skippedSection
                        }
                    }
                    .padding(24)
                }
                footer
            }
        }
        .toolbar {
            ToolbarItem {
                Button { model.scan() } label: { Label("Aggiorna", systemImage: "arrow.clockwise") }
                    .disabled(model.isScanning)
            }
        }
    }

    private var explanation: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "info.circle.fill")
                .font(.title2)
                .foregroundStyle(OrderlyTheme.amber)
            VStack(alignment: .leading, spacing: 4) {
                Text("Cosa farebbero le tue regole in \(model.watchedFoldersSummary)").font(.headline)
                Text("**Non è stato spostato nulla.** Scegli i file e premi Ordina. Puoi annullare tutto dalla Cronologia.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("Ho controllato \(model.watchedFoldersSummary). Per ogni file vedi dove si trova e dove andrebbe. I file con destinazione Cestino hanno il loro pulsante.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .orderlyCard()
    }

    private var skippedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lasciati dove sono").font(.title3.bold())
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.preview.skipped, id: \.file.url) { skip in
                    HStack {
                        Text(skip.file.name).font(.callout)
                        Spacer()
                        Text(skip.reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .orderlyCard()
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Selezionati").font(.caption).foregroundStyle(.secondary)
                Text("\(model.selectedFiles) di \(model.totalFiles) file")
                    .font(.title2.bold())
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.default, value: model.selectedFiles)
            }
            if model.isScanning { ProgressView().controlSize(.small) }
            Spacer()
            Button("Inverti selezione") { model.invertSelection() }
                .buttonStyle(.glass)
            if model.selectedTrashCount > 0 {
                Button("Sposta nel Cestino (\(model.selectedTrashCount))") { model.prepareTrash() }
                    .buttonStyle(.glass)
                    .tint(OrderlyTheme.coral)
                    .disabled(model.isScanning)
                    .help("Solo i file selezionati con destinazione Cestino. Prima della conferma vedi l'elenco.")
            }
            Button("Ordina \(model.selectedMoveCount) file") { model.prepareOrganize() }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.amber)
                .disabled(model.selectedMoveCount == 0 || model.isScanning)
                .help("Sposta o rinomina i file selezionati nella destinazione indicata. Prima della conferma vedi l'elenco.")
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}

private struct RuleGroupSection: View {
    let rule: OrganizerRule?
    let name: String
    let proposals: [OrganizerProposal]
    @Bindable var model: OrganizerModel

    var body: some View {
        let allOn = proposals.allSatisfy { model.selected.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle("", isOn: Binding(get: { allOn }, set: { model.setSelected($0, proposals) }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Tutti i file di \(name)")
                Text(name).font(.title3.bold())
                Text("\(proposals.count) file")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(OrderlyTheme.amber.opacity(0.18), in: .capsule)
                    .foregroundStyle(OrderlyTheme.amber)
            }
            if let rule {
                Text("Se \(rule.conditionSummary) → \(rule.actionSummary)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !rule.isPreselected {
                    Text("Partono deselezionati: spunta quelli che non ti servono più. Un file spuntato qui viene tolto dalle altre regole; quelli non spuntati vengono ordinati.")
                        .font(.callout)
                        .foregroundStyle(OrderlyTheme.coral)
                }
            }
            VStack(spacing: 0) {
                ForEach(proposals) { proposal in
                    ProposalRow(proposal: proposal, model: model)
                    if proposal.id != proposals.last?.id { Divider() }
                }
            }
            .orderlyCard()
        }
    }
}

private struct ProposalRow: View {
    let proposal: OrganizerProposal
    @Bindable var model: OrganizerModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: Binding(get: { model.selected.contains(proposal.id) }, set: { _ in model.toggle(proposal) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityLabel("\(proposal.file.name), \(target)")
            Image(nsImage: NSWorkspace.shared.icon(forFile: proposal.file.url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(proposal.file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if proposal.ruleNames.count > 1 {
                        Text("+ " + proposal.ruleNames.dropFirst().joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let alternative = model.alternatives(to: proposal).first {
                        Text("oppure \(alternative.ruleNames.first ?? "altra regola"): scegline una")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if proposal.renamedForCollision {
                        Text("nome già usato: verrà aggiunto un numero").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    Text("Da").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    Text(OrganizerPlanner.displayPath(proposal.file.url.deletingLastPathComponent()))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(proposal.outcome == .trash ? OrderlyTheme.coral : OrderlyTheme.amber)
                    Text(verb).font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    Text(target)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(proposal.outcome == .trash ? OrderlyTheme.coral : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: proposal.file.sizeInBytes, countStyle: .file))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            PaperlessButton(file: proposal.file.url)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([proposal.file.url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Mostra nel Finder")
        }
        .padding(.vertical, 6)
        .contextMenu {
            PaperlessMenuItem(file: proposal.file.url)
            Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting([proposal.file.url]) }
        }
    }

    private var icon: String {
        switch proposal.outcome {
        case .trash: "trash"
        case .move: proposal.isRenameOnly ? "pencil" : "arrow.right"
        }
    }

    private var verb: String {
        switch proposal.outcome {
        case .trash: "nel"
        case .move: proposal.isRenameOnly ? "rinomina in" : "a"
        }
    }

    private var target: String {
        switch proposal.outcome {
        case .trash: "Cestino"
        case .move(let destination):
            proposal.isRenameOnly ? destination.lastPathComponent : OrganizerPlanner.displayPath(destination)
        }
    }
}

// MARK: - Regole

private struct RulesTab: View {
    @Bindable var model: OrganizerModel
    @State private var confirmReset = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Le regole si applicano in ordine, solo ai file al primo livello delle cartelle indicate.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Apri rules.json") { model.openRulesFile() }
                        .buttonStyle(.glass)
                    Button("Ricarica") {
                        model.loadRules()
                        model.scan()
                    }
                    .buttonStyle(.glass)
                    Menu {
                        Button("Ripristina regole predefinite") { confirmReset = true }
                            .disabled(!model.rulesEditable)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Altre azioni")
                    Button {
                        model.newRule()
                    } label: {
                        Label("Nuova regola", systemImage: "plus")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(OrderlyTheme.amber)
                    .disabled(!model.rulesEditable)
                }
                ForEach(model.sortedRules) { rule in
                    RuleCard(rule: rule, model: model)
                }
            }
            .padding(24)
        }
        .confirmationDialog("Ripristinare le regole predefinite?", isPresented: $confirmReset) {
            Button("Ripristina", role: .destructive) { model.resetToPresets() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Le tue regole attuali vengono sostituite. Prima ne viene salvata una copia con la data nel nome, accanto a rules.json.")
        }
    }
}

private struct RuleCard: View {
    let rule: OrganizerRule
    @Bindable var model: OrganizerModel
    @State private var confirmDelete = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("#\(rule.priority)")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(OrderlyTheme.amber)
                .frame(width: 36, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(rule.name).font(.headline)
                    Text(rule.foldersSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("\(Text("Se:").bold()) \(rule.conditionSummary)")
                    .font(.callout)
                Text("\(Text("Allora:").bold()) \(rule.actionSummary)")
                    .font(.callout)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Toggle("", isOn: Binding(get: { rule.enabled }, set: { model.setEnabled($0, for: rule) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Regola \(rule.name) attiva")
                HStack(spacing: 4) {
                    Button { model.move(rule, by: -1) } label: { Image(systemName: "chevron.up") }
                        .help("Prima")
                    Button { model.move(rule, by: 1) } label: { Image(systemName: "chevron.down") }
                        .help("Dopo")
                    Button { model.editingRule = rule } label: { Image(systemName: "pencil") }
                        .help("Modifica")
                        .accessibilityLabel("Modifica \(rule.name)")
                    Button { confirmDelete = true } label: { Image(systemName: "trash") }
                        .help("Elimina")
                        .accessibilityLabel("Elimina \(rule.name)")
                }
                .buttonStyle(.borderless)
            }
        }
        .disabled(!model.rulesEditable)
        .opacity(rule.enabled ? 1 : 0.55)
        .orderlyCard()
        .contextMenu {
            Button("Modifica…") { model.editingRule = rule }
            Button("Elimina regola…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("Eliminare la regola «\(rule.name)»?", isPresented: $confirmDelete) {
            Button("Elimina", role: .destructive) { model.delete(rule) }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Prima viene salvata una copia delle regole attuali con la data nel nome, accanto a rules.json.")
        }
    }
}

// MARK: - Duplicati

private struct DuplicatesTab: View {
    @Bindable var model: OrganizerModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    folders
                    if model.isFindingDuplicates {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(model.duplicateProgress ?? "Ricerca…").monospacedDigit()
                            Spacer()
                            Button("Annulla") { model.cancelDuplicates() }.buttonStyle(.glass)
                        }
                        .orderlyCard()
                    } else if model.duplicatesSearched && model.groups.isEmpty {
                        ContentUnavailableView("Nessun duplicato", systemImage: "doc.on.doc",
                                               description: Text("Nelle cartelle scelte non ci sono file identici."))
                    }
                    if model.duplicatesSearched && !model.isFindingDuplicates && model.skippedCloudFiles > 0 {
                        Label("\(model.skippedCloudFiles) file su iCloud non scaricati sul Mac non sono stati controllati: leggerli li avrebbe scaricati.",
                              systemImage: "icloud")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.groups) { group in
                        DuplicateCard(group: group, model: model)
                    }
                }
                .padding(24)
            }
            if !model.groups.isEmpty { footer }
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Cartelle da confrontare").font(.headline)
                Spacer()
                Button("Aggiungi cartella…") { model.addDuplicateFolder() }
                    .buttonStyle(.glass)
                Button("Cerca duplicati") { model.findDuplicates() }
                    .buttonStyle(.glassProminent)
                    .tint(OrderlyTheme.amber)
                    .disabled(model.isFindingDuplicates || model.duplicateFolders.isEmpty)
            }
            ForEach(model.duplicateFolders, id: \.self) { folder in
                HStack {
                    Image(systemName: "folder")
                    Text(OrganizerPlanner.displayPath(folder))
                        .font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button { model.removeDuplicateFolder(folder) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .disabled(model.isFindingDuplicates)
                }
            }
            Text("Si confrontano anche le sottocartelle. Sono identici solo i file uguali byte per byte. Partono inclusi solo i gruppi di copie evidenti (nome con «(1)» o «copia», o stessa cartella). Lo spazio indicato può essere minore per le copie clonate da APFS.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .orderlyCard()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Spazio recuperabile").font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: model.reclaimableBytes, countStyle: .file))
                    .font(.title2.bold())
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.default, value: model.reclaimableBytes)
            }
            Text("\(model.activeGroups.count) gruppi").foregroundStyle(.secondary)
            Spacer()
            if !model.groups.isEmpty {
                let allIncluded = model.ignoredGroups.isEmpty
                Button(allIncluded ? "Deseleziona tutto" : "Seleziona tutto") {
                    model.setAllDuplicateGroups(included: !allIncluded)
                }
                .buttonStyle(.glass)
                .disabled(model.isFindingDuplicates)
            }
            Button("Sposta duplicati nel Cestino") { model.prepareDuplicates() }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.coral)
                .disabled(model.activeGroups.isEmpty)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}

private struct DuplicateCard: View {
    let group: DuplicateGroup
    @Bindable var model: OrganizerModel

    var body: some View {
        let original = model.original(of: group)
        let ignored = model.ignoredGroups.contains(group.id)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: original.url.path(percentEncoded: false)))
                    .resizable()
                    .frame(width: 24, height: 24)
                Text(original.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(group.files.count) copie · \(ByteCountFormatter.string(fromByteCount: group.sizeInBytes, countStyle: .file)) ciascuna")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Includi", isOn: Binding(
                    get: { !ignored },
                    set: { on in if on { model.ignoredGroups.remove(group.id) } else { model.ignoredGroups.insert(group.id) } }
                ))
                .toggleStyle(.checkbox)
            }
            HStack(alignment: .top, spacing: 10) {
                box(title: "Mantieni (Originale)", color: OrderlyTheme.green, files: [original], canPromote: false)
                box(title: "Sposta nel Cestino", color: OrderlyTheme.coral,
                    files: group.files.filter { $0.url != original.url }, canPromote: true)
            }
            .opacity(ignored ? 0.45 : 1)
        }
        .orderlyCard()
    }

    private func box(title: String, color: Color, files: [DuplicateFile], canPromote: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
            ForEach(files) { file in
                HStack(spacing: 6) {
                    Text(OrganizerPlanner.displayPath(file.url))
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if canPromote {
                        Button("Tieni questo") { model.keep[group.id] = file.url }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url])
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .help("Mostra nel Finder")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: .rect(cornerRadius: OrderlyTheme.rowRadius))
    }
}

// MARK: - File grandi

private struct LargeFilesTab: View {
    @Bindable var model: OrganizerModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if model.isFindingLarge {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Cerco i file più grandi…")
                            Spacer()
                        }
                        .orderlyCard()
                    } else if model.largeSearched && model.largeFiles.isEmpty {
                        ContentUnavailableView("Nessun file grande", systemImage: "externaldrive",
                                               description: Text("Nessun file supera \(model.largeThresholdMB) MB nelle cartelle scelte."))
                    }
                    if model.largeSearched && !model.isFindingLarge && model.largeSkippedCloud > 0 {
                        Label("\(model.largeSkippedCloud) file su iCloud non scaricati sul Mac non sono stati controllati.", systemImage: "icloud")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if !model.largeFiles.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(model.largeFiles) { file in
                                LargeFileRow(file: file, model: model)
                                if file.id != model.largeFiles.last?.id { Divider() }
                            }
                        }
                        .orderlyCard()
                    }
                }
                .padding(24)
            }
            if !model.largeFiles.isEmpty { footer }
        }
        .task { if !model.largeSearched { model.findLargeFiles() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("File più grandi di").font(.headline)
                Picker("Soglia", selection: $model.largeThresholdMB) {
                    ForEach([50, 100, 500, 1000], id: \.self) { Text($0 >= 1000 ? "1 GB" : "\($0) MB").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Cerca") { model.findLargeFiles() }
                    .buttonStyle(.glassProminent)
                    .tint(OrderlyTheme.amber)
                    .disabled(model.isFindingLarge || model.duplicateFolders.isEmpty)
            }
            Text("Cartelle: " + model.duplicateFolders.map { OrganizerPlanner.displayPath($0) }.joined(separator: ", ") + " (le stesse dei Duplicati), con le sottocartelle. Niente è selezionato: scegli tu cosa togliere.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .orderlyCard()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Selezionati").font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: model.largeSelectedBytes, countStyle: .file))
                    .font(.title2.bold())
                    .monospacedDigit()
            }
            Text("\(model.largeFiles.count) file").foregroundStyle(.secondary)
            Spacer()
            Button("Sposta nel Cestino (\(model.largeSelected.count))") { model.prepareLargeTrash() }
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.coral)
                .disabled(model.largeSelected.isEmpty)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
        .padding(12)
    }
}

private struct LargeFileRow: View {
    let file: LargeFile
    @Bindable var model: OrganizerModel

    var body: some View {
        HStack(spacing: 10) {
            Toggle("Seleziona \(file.url.lastPathComponent)", isOn: Binding(
                get: { model.largeSelected.contains(file.id) },
                set: { on in if on { model.largeSelected.insert(file.id) } else { model.largeSelected.remove(file.id) } }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(OrganizerPlanner.displayPath(file.url.deletingLastPathComponent()))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let used = file.lastUsed ?? file.modified {
                Text((file.lastUsed == nil ? "modificato " : "aperto ") + used.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(ByteCountFormatter.string(fromByteCount: file.sizeInBytes, countStyle: .file))
                .font(.callout.monospacedDigit())
                .frame(minWidth: 70, alignment: .trailing)
            PaperlessButton(file: file.url)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Mostra nel Finder")
        }
        .padding(.vertical, 6)
        .contextMenu {
            PaperlessMenuItem(file: file.url)
            Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        }
    }
}
