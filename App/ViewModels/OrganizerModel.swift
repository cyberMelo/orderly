import AppKit
import CoreEngine
import Foundation
import Observation

@MainActor
@Observable
final class OrganizerModel {
    enum Tab: String, CaseIterable, Identifiable {
        case preview, rules, duplicates, large
        var id: String { rawValue }
        var title: String {
            switch self {
            case .preview: "Anteprima"
            case .rules: "Regole"
            case .duplicates: "Duplicati"
            case .large: "File grandi"
            }
        }
    }

    var tab: Tab = .preview

    // MARK: Regole
    var ruleSet = RuleSet(rules: [])
    var rulesError: String?
    var editingRule: OrganizerRule?

    // MARK: Anteprima
    var preview = OrganizerPreview()
    var selected: Set<String> = []
    var isScanning = false
    var pendingPlan: ExecutionPlan?
    private var scanTask: Task<Void, Never>?

    // MARK: Duplicati
    var duplicateFolders: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Downloads", "Documents", "Desktop"].map { home.appending(path: $0, directoryHint: .isDirectory) }
    }()
    var groups: [DuplicateGroup] = []
    /// Per ogni gruppo, il file da tenere scelto dall'utente (se diverso da quello proposto).
    var keep: [String: URL] = [:]
    /// Gruppi esclusi dalla pulizia.
    var ignoredGroups: Set<String> = []
    var isFindingDuplicates = false
    var duplicatesSearched = false
    var duplicateProgress: String?
    /// File su iCloud non scaricati, saltati per non scaricarli.
    var skippedCloudFiles = 0
    var pendingDuplicatesPlan: ExecutionPlan?

    // MARK: File grandi (stesse cartelle dei duplicati)
    var largeThresholdMB = 50
    var largeFiles: [LargeFile] = []
    var largeSelected: Set<URL> = []
    var isFindingLarge = false
    var largeSearched = false
    var largeSkippedCloud = 0
    var pendingLargePlan: ExecutionPlan?
    private var duplicateTask: Task<Void, Never>?

    var selectedProposals: [OrganizerProposal] {
        preview.proposals.filter { selected.contains($0.id) }
    }

    /// Proposte raggruppate per la prima regola che le riguarda, in ordine di priorità.
    struct RuleGroup: Identifiable {
        let rule: OrganizerRule?
        let name: String
        let proposals: [OrganizerProposal]
        var id: String { rule?.id.uuidString ?? name }
    }

    var proposalsByRule: [RuleGroup] {
        let grouped = Dictionary(grouping: preview.proposals) { $0.ruleIDs.first }
        return grouped.map { id, proposals in
            let rule = ruleSet.rules.first { $0.id == id }
            return RuleGroup(rule: rule, name: rule?.name ?? proposals.first?.ruleNames.first ?? "Regola", proposals: proposals)
        }
        .sorted { ($0.rule?.priority ?? .max, $0.name) < ($1.rule?.priority ?? .max, $1.name) }
    }

    /// File distinti (un file con due proposte alternative conta una volta).
    var totalFiles: Int { Set(preview.proposals.map(\.file.url)).count }
    var selectedFiles: Int { Set(selectedProposals.map(\.file.url)).count }

    var selectedMoveCount: Int { selectedProposals.filter { $0.outcome != .trash }.count }
    var selectedTrashCount: Int { selectedProposals.filter { $0.outcome == .trash }.count }

    func setSelected(_ on: Bool, _ proposals: [OrganizerProposal]) {
        if on {
            proposals.forEach(select)
        } else {
            selected.subtract(proposals.map(\.id))
        }
    }

    /// Includi o escludi in un colpo tutti i gruppi di duplicati trovati.
    func setAllDuplicateGroups(included: Bool) {
        ignoredGroups = included ? [] : Set(groups.map(\.id))
    }

    var activeGroups: [DuplicateGroup] {
        groups.filter { !ignoredGroups.contains($0.id) }
    }

    var reclaimableBytes: Int64 {
        activeGroups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    func original(of group: DuplicateGroup) -> DuplicateFile {
        keep[group.id].flatMap { url in group.files.first { $0.url == url } } ?? group.original
    }

    // MARK: - Regole

    /// Contenuto di rules.json all'ultima lettura: si salva solo se il file è ancora quello.
    private var rulesOnDisk: Data?

    /// Le regole si possono modificare solo se rules.json è stato letto correttamente.
    var rulesEditable: Bool { rulesLoaded }
    private(set) var rulesLoaded = false

    func loadRules() {
        do {
            ruleSet = try RuleStore.load()
            rulesOnDisk = RuleStore.currentData()
            rulesLoaded = true
            rulesError = nil
        } catch {
            // Mai salvare sopra un file non valido: le modifiche restano bloccate finché non viene corretto.
            rulesLoaded = false
            rulesOnDisk = nil
            ruleSet = RuleSet(rules: [])
            preview = OrganizerPreview()
            selected = []
            rulesError = "rules.json non è valido: correggilo (Apri rules.json) e premi Ricarica. Finché non è valido Orderly non lo modifica. Dettaglio: \(error.localizedDescription)"
        }
    }

    func saveRules(datedBackup: Bool = false) {
        guard rulesLoaded else { return }
        do {
            rulesOnDisk = try RuleStore.save(ruleSet, expecting: rulesOnDisk, datedBackup: datedBackup)
            rulesError = nil
        } catch RuleStore.StoreError.changedOnDisk {
            loadRules()
            if rulesError == nil {
                rulesError = RuleStore.StoreError.changedOnDisk.errorDescription
            }
        } catch {
            rulesError = error.localizedDescription
        }
        scan()
    }

    func setEnabled(_ enabled: Bool, for rule: OrganizerRule) {
        guard rulesLoaded else { return }
        guard let index = ruleSet.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        ruleSet.rules[index].enabled = enabled
        saveRules()
    }

    /// "Download e Scrivania": le cartelle guardate dalle regole attive.
    var watchedFoldersSummary: String {
        var names: [String] = []
        for rule in ruleSet.activeRules {
            for folder in rule.sourceFolders {
                let name = Self.friendlyName(folder)
                if !names.contains(name) { names.append(name) }
            }
        }
        guard let last = names.popLast() else { return "le cartelle delle regole" }
        return names.isEmpty ? last : names.joined(separator: ", ") + " e " + last
    }

    static func friendlyName(_ path: String) -> String {
        switch path {
        case "~/Downloads": "Download"
        case "~/Desktop": "Scrivania"
        case "~/Documents": "Documenti"
        case "~/Pictures": "Immagini"
        default: (path as NSString).lastPathComponent
        }
    }

    var sortedRules: [OrganizerRule] {
        ruleSet.rules.sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }
    }

    func newRule() {
        guard rulesLoaded else { return }
        let next = (ruleSet.rules.map(\.priority).max() ?? 0) + 1
        editingRule = OrganizerRule(name: "Nuova regola", priority: next, sourceFolders: ["~/Downloads"],
                                    conditions: [.extensions(["pdf"])], actions: [.move(to: "~/Documents/{kind}")])
    }

    func save(_ rule: OrganizerRule) {
        guard rulesLoaded else { return }
        if let index = ruleSet.rules.firstIndex(where: { $0.id == rule.id }) {
            ruleSet.rules[index] = rule
        } else {
            ruleSet.rules.append(rule)
        }
        normalizePriorities()
        saveRules()
    }

    /// Rimette le regole predefinite (la versione attuale resta in rules.json.bak).
    func resetToPresets() {
        guard rulesLoaded else { return }
        ruleSet = RuleSet.presets
        saveRules(datedBackup: true)
    }

    func delete(_ rule: OrganizerRule) {
        guard rulesLoaded else { return }
        ruleSet.rules.removeAll { $0.id == rule.id }
        normalizePriorities()
        saveRules(datedBackup: true)
    }

    func move(_ rule: OrganizerRule, by offset: Int) {
        guard rulesLoaded else { return }
        var ordered = sortedRules
        guard let index = ordered.firstIndex(where: { $0.id == rule.id }) else { return }
        let target = index + offset
        guard ordered.indices.contains(target) else { return }
        ordered.swapAt(index, target)
        for (position, item) in ordered.enumerated() {
            if let original = ruleSet.rules.firstIndex(where: { $0.id == item.id }) {
                ruleSet.rules[original].priority = position + 1
            }
        }
        saveRules()
    }

    private func normalizePriorities() {
        for (position, item) in sortedRules.enumerated() {
            if let index = ruleSet.rules.firstIndex(where: { $0.id == item.id }) {
                ruleSet.rules[index].priority = position + 1
            }
        }
    }

    func openRulesFile() {
        NSWorkspace.shared.open([RuleStore.fileURL()], withApplicationAt: URL(filePath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Anteprima

    func scan() {
        guard rulesLoaded else { return }
        scanTask?.cancel()
        isScanning = true
        let ruleSet = ruleSet
        scanTask = Task {
            let found = await Task.detached { await OrganizerScanner().preview(ruleSet) }.value
            guard !Task.isCancelled else { return }
            // Le scelte già fatte restano: i file già visti tengono la loro spunta,
            // solo quelli nuovi prendono la selezione predefinita.
            let known = Set(preview.proposals.map(\.id))
            let defaults = Set(found.defaultSelection(rules: ruleSet.rules).map(\.id))
            let previous = selected
            preview = found
            let wanted = found.proposals.filter { known.contains($0.id) ? previous.contains($0.id) : defaults.contains($0.id) }
            // Al massimo una proposta per file: vince la scelta già fatta dall'utente.
            var seen = Set<URL>()
            let ordered = wanted.filter { known.contains($0.id) } + wanted.filter { !known.contains($0.id) }
            selected = Set(ordered.filter { seen.insert($0.file.url).inserted }.map(\.id))
            isScanning = false
        }
    }

    func invertSelection() {
        let inverted = preview.proposals.filter { !selected.contains($0.id) }
        // Al massimo una proposta per file: a parità, meglio ordinare che cestinare.
        var seen = Set<URL>()
        let ordered = inverted.filter { $0.outcome != .trash } + inverted.filter { $0.outcome == .trash }
        selected = Set(ordered.filter { seen.insert($0.file.url).inserted }.map(\.id))
    }

    func toggle(_ proposal: OrganizerProposal) {
        if selected.contains(proposal.id) {
            selected.remove(proposal.id)
        } else {
            select(proposal)
        }
    }

    /// Seleziona una proposta e toglie le alternative per lo stesso file (es. Cestino oppure ordina).
    private func select(_ proposal: OrganizerProposal) {
        for other in preview.proposals where other.file.url == proposal.file.url && other.id != proposal.id {
            selected.remove(other.id)
        }
        selected.insert(proposal.id)
    }

    /// Altre proposte per lo stesso file, per spiegare l'alternativa nella riga.
    func alternatives(to proposal: OrganizerProposal) -> [OrganizerProposal] {
        preview.proposals.filter { $0.file.url == proposal.file.url && $0.id != proposal.id }
    }

    /// File scelti per il Cestino che un'altra regola saprebbe ordinare (fatture, screenshot...):
    /// prima di confermare si chiede se ordinarli invece.
    var trashWarning: [OrganizerProposal] = []

    /// Ordina (sposta o rinomina) solo i file selezionati che hanno una destinazione.
    func prepareOrganize() {
        let chosen = selectedProposals.filter { $0.outcome != .trash }
        guard !chosen.isEmpty else { return }
        // I nomi già usati si ricalcolano sui soli file scelti: niente "(1)" inutili.
        pendingPlan = OrganizerPlanner.plan(CollisionResolver.resolve(chosen).proposals)
    }

    /// Cestina solo i file selezionati per il Cestino. Prima avvisa se un'altra regola li saprebbe ordinare.
    func prepareTrash(warn: Bool = true) {
        let chosen = selectedProposals.filter { $0.outcome == .trash }
        guard !chosen.isEmpty else { return }
        let risky = chosen.filter { proposal in
            alternatives(to: proposal).contains { $0.outcome != .trash }
        }
        if warn, !risky.isEmpty {
            trashWarning = risky
            return
        }
        pendingPlan = OrganizerPlanner.plan(chosen)
    }

    /// Dall'avviso: quei file non vanno nel Cestino ma restano selezionati per "Ordina".
    func organizeInsteadOfTrashing() {
        for proposal in trashWarning {
            if let alternative = alternatives(to: proposal).first(where: { $0.outcome != .trash }) {
                select(alternative)
            }
        }
        trashWarning = []
        prepareTrash(warn: false)
    }

    /// Dall'avviso: toglie quei file dalla selezione.
    func dropWarnedFiles() {
        selected.subtract(trashWarning.map(\.id))
        trashWarning = []
        prepareTrash(warn: false)
    }

    /// Dall'avviso: cestina comunque.
    func trashAnyway() {
        trashWarning = []
        prepareTrash(warn: false)
    }

    func confirm(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingPlan = nil
        await appModel.execute(plan)
        scan()
    }

    // MARK: - Duplicati

    func addDuplicateFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Aggiungi"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !duplicateFolders.contains(url) {
            duplicateFolders.append(url)
        }
    }

    func removeDuplicateFolder(_ url: URL) {
        duplicateFolders.removeAll { $0 == url }
    }

    func findDuplicates() {
        duplicateTask?.cancel()
        isFindingDuplicates = true
        duplicateProgress = "Elenco dei file…"
        let folders = duplicateFolders
        duplicateTask = Task {
            let found = await Task.detached {
                await DuplicateFinder().search(in: folders) { progress in
                    Task { @MainActor [weak self] in self?.duplicateProgress = progress.description }
                }
            }.value
            guard !Task.isCancelled else { return }
            groups = found.groups
            skippedCloudFiles = found.skippedCloudFiles
            keep = [:]
            // Preselezionate solo le copie evidenti; le altre (es. stesso file in due progetti) da spuntare a mano.
            ignoredGroups = Set(found.groups.filter { !$0.isObviousCopy }.map(\.id))
            isFindingDuplicates = false
            duplicatesSearched = true
            duplicateProgress = nil
        }
    }

    func cancelDuplicates() {
        duplicateTask?.cancel()
        isFindingDuplicates = false
        duplicateProgress = nil
    }

    func prepareDuplicates() {
        let plan = OrganizerPlanner.duplicatesPlan(activeGroups, keeping: keep)
        guard !plan.items.isEmpty else { return }
        pendingDuplicatesPlan = plan
    }

    func confirmDuplicates(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingDuplicatesPlan = nil
        let result = await appModel.execute(plan)
        // Si tolgono dalla lista solo i file davvero spostati.
        let failed = Set((result?.failures ?? []).map(\.source))
        let removed = result == nil ? [] : Set(plan.items.map(\.source)).subtracting(failed)
        groups = groups.compactMap { group in
            let left = group.files.filter { !removed.contains($0.url) }
            return left.count > 1 ? DuplicateGroup(id: group.id, sizeInBytes: group.sizeInBytes, files: left) : nil
        }
    }

    // MARK: - File grandi

    var largeSelectedBytes: Int64 {
        largeFiles.filter { largeSelected.contains($0.id) }.reduce(0) { $0 + $1.sizeInBytes }
    }

    func findLargeFiles() {
        guard !isFindingLarge else { return }
        isFindingLarge = true
        let folders = duplicateFolders
        let threshold = Int64(largeThresholdMB) * 1024 * 1024
        Task {
            let result = await Task.detached { LargeFileFinder(threshold: threshold).search(in: folders) }.value
            largeFiles = result.files
            largeSkippedCloud = result.skippedCloudFiles
            // Nessuna preselezione: sono file tuoi, si sceglie uno per uno.
            largeSelected.formIntersection(Set(result.files.map(\.id)))
            isFindingLarge = false
            largeSearched = true
        }
    }

    func prepareLargeTrash() {
        let files = largeFiles.filter { largeSelected.contains($0.id) }
        guard !files.isEmpty else { return }
        pendingLargePlan = LargeFileFinder.trashPlan(files)
    }

    func confirmLarge(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingLargePlan = nil
        let result = await appModel.execute(plan)
        let failed = Set((result?.failures ?? []).map(\.source))
        let removed = result == nil ? [] : Set(plan.items.map(\.source)).subtracting(failed)
        largeFiles.removeAll { removed.contains($0.url) }
        largeSelected.subtract(removed)
    }
}
