import Foundation

/// Trova i file da valutare nelle cartelle delle regole (solo primo livello).
public struct OrganizerScanner: Sendable {
    /// Download non ancora finiti e file temporanei: mai toccati.
    public static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "opdownload", "!ut"]

    public let engine: RuleEngine
    public let safetyGuard: SafetyGuard
    /// File modificati da meno di così vengono ignorati (potrebbero essere ancora in scrittura).
    public let settleInterval: TimeInterval

    public init(engine: RuleEngine = RuleEngine(), safetyGuard: SafetyGuard = SafetyGuard(), settleInterval: TimeInterval = 15) {
        self.engine = engine
        self.safetyGuard = safetyGuard
        self.settleInterval = settleInterval
    }

    /// Sotto questa età un file `~$…` può appartenere a un documento ancora aperto.
    static let officeLockAge: TimeInterval = 7 * 86_400

    static func isOfficeLock(_ name: String) -> Bool { name.hasPrefix("~$") }

    /// Valuta le regole su tutte le cartelle e risolve le collisioni.
    public func preview(_ ruleSet: RuleSet) async -> OrganizerPreview {
        let rules = ruleSet.activeRules
        var seen = Set<String>()
        var proposals: [OrganizerProposal] = []
        var waiting = 0
        for folder in folders(of: rules) {
            if Task.isCancelled { break }
            let (ready, recent) = filesAndRecent(in: folder)
            waiting += recent
            for file in ready {
                let key = SafetyGuard.canonicalPath(file.url)
                guard seen.insert(key).inserted else { continue }
                // I residui di Office si possono solo cestinare, mai spostare tra i documenti.
                let rules = Self.isOfficeLock(file.name) ? rules.filter { $0.actions.contains { $0.type == .trash } } : rules
                guard let proposal = engine.evaluate(file, rules: rules) else { continue }
                proposals.append(proposal)
                // Regola proposta ma non preselezionata (es. "File vecchi"): se l'utente non la sceglie,
                // il file si può ancora ordinare con le altre regole.
                if let firstID = proposal.ruleIDs.first,
                   let first = rules.first(where: { $0.id == firstID }), !first.isPreselected,
                   let alternative = engine.evaluate(file, rules: rules.filter { $0.id != firstID }) {
                    proposals.append(alternative)
                }
            }
        }
        proposals.sort { $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending }
        var preview = CollisionResolver.resolve(proposals)
        preview.waitingFiles = waiting
        return preview
    }

    /// Cartelle controllate dalle regole, senza ripetizioni.
    public func folders(of rules: [OrganizerRule]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for rule in rules {
            for path in rule.sourceFolders {
                let url = engine.resolveFolder(path, relativeTo: nil)
                if seen.insert(SafetyGuard.canonicalPath(url)).inserted { result.append(url) }
            }
        }
        return result
    }

    /// File normali al primo livello della cartella, esclusi nascosti, download parziali e file in uso.
    public func files(in folder: URL) -> [FileFacts] {
        filesAndRecent(in: folder).ready
    }

    /// File pronti e numero di file modificati da troppo poco.
    func filesAndRecent(in folder: URL) -> (ready: [FileFacts], recent: Int) {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isHiddenKey]
        ) else { return ([], 0) }
        let limit = engine.now.addingTimeInterval(-settleInterval)
        var recent = 0
        let ready = children.compactMap { url -> FileFacts? in
            let name = url.lastPathComponent
            // Word crea i suoi `~$…` come file nascosti: sono gli unici nascosti da guardare.
            let hidden = (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden ?? false
            guard !name.hasPrefix("."), !hidden || Self.isOfficeLock(name),
                  !Self.partialExtensions.contains(url.pathExtension.lowercased()),
                  (try? safetyGuard.validate(url)) != nil,
                  let facts = FileFacts.read(url)
            else { return nil }
            // `~$documento.docx` recente: il documento può essere aperto in Office.
            if Self.isOfficeLock(name), (facts.modified ?? engine.now) > engine.now.addingTimeInterval(-Self.officeLockAge) { return nil }
            if let modified = facts.modified, modified > limit {
                recent += 1
                return nil
            }
            return facts
        }
        return (ready, recent)
    }
}

/// Evita che due file finiscano nello stesso posto, o sopra un file esistente.
public enum CollisionResolver {
    /// Assegna a ogni proposta una destinazione libera (`nome (1).ext`) o la scarta se la regola dice `skip`.
    public static func resolve(
        _ proposals: [OrganizerProposal],
        exists: (URL) -> Bool = FileSystem.itemExists(at:)
    ) -> OrganizerPreview {
        var reserved = Set<String>()
        let sources = Set(proposals.map { key($0.file.url) })
        var result = OrganizerPreview()

        // Un posto lasciato libero da un file che si sposta non conta come libero:
        // l'ordine di esecuzione non è garantito, quindi si resta prudenti.
        func occupied(_ url: URL) -> Bool { reserved.contains(key(url)) || exists(url) }

        for var proposal in proposals {
            // Si riparte sempre dalla destinazione chiesta: così si può ricalcolare sui soli file scelti.
            proposal.outcome = proposal.requested
            proposal.renamedForCollision = false
            guard let destination = proposal.destination else {
                result.proposals.append(proposal)
                continue
            }
            if !occupied(destination) {
                reserved.insert(key(destination))
                result.proposals.append(proposal)
                continue
            }
            switch proposal.onCollision {
            case .skip:
                let reason = reserved.contains(key(destination)) || sources.contains(key(destination))
                    ? "Un altro file va già in \(destination.lastPathComponent)"
                    : "Esiste già \(destination.lastPathComponent) nella destinazione"
                result.skipped.append(OrganizerSkip(file: proposal.file, reason: reason))
            case .renameUnique:
                let free = FileSystem.availableURL(for: destination, exists: occupied)
                reserved.insert(key(free))
                proposal.outcome = .move(to: free)
                proposal.renamedForCollision = true
                result.proposals.append(proposal)
            }
        }
        return result
    }

    /// APFS di solito non distingue le maiuscole.
    static func key(_ url: URL) -> String {
        SafetyGuard.canonicalPath(url).lowercased()
    }
}

/// Trasforma proposte e duplicati in piani per il SafetyLayer.
public enum OrganizerPlanner {
    public static func plan(_ proposals: [OrganizerProposal]) -> ExecutionPlan {
        let items = proposals.map { proposal -> ExecutionItem in
            let rule = proposal.ruleNames.joined(separator: " + ")
            switch proposal.outcome {
            case .trash:
                return ExecutionItem(source: proposal.file.url, action: .trash, sizeInBytes: proposal.file.sizeInBytes,
                                     risk: .moderate, reason: "Regola \(rule): nel Cestino")
            case .move(let destination):
                if proposal.isRenameOnly {
                    return ExecutionItem(source: proposal.file.url, action: .rename(to: destination.lastPathComponent),
                                         sizeInBytes: proposal.file.sizeInBytes,
                                         reason: "Regola \(rule): rinomina")
                }
                return ExecutionItem(source: proposal.file.url, action: .move(to: destination),
                                     sizeInBytes: proposal.file.sizeInBytes,
                                     reason: "Regola \(rule): sposta")
            }
        }
        let moved = items.filter { $0.action != .trash }.count
        let trashed = items.count - moved
        var parts: [String] = []
        if moved > 0 { parts.append("\(moved) spostati o rinominati") }
        if trashed > 0 { parts.append("\(trashed) nel Cestino") }
        return ExecutionPlan(module: .organizer, title: "Ordina \(items.count) file",
                             detail: parts.joined(separator: ", "), items: items)
    }

    public static func duplicatesPlan(_ groups: [DuplicateGroup], keeping keep: [String: URL] = [:]) -> ExecutionPlan {
        var items: [ExecutionItem] = []
        for group in groups {
            // Confronto sui percorsi canonici: /var e /private/var (o un URL con / finale) sono lo stesso file.
            let original = keep[group.id].flatMap { url in
                let wanted = SafetyGuard.canonicalPath(url)
                return group.files.first { SafetyGuard.canonicalPath($0.url) == wanted }
            } ?? group.original
            let originalPath = SafetyGuard.canonicalPath(original.url)
            for file in group.files where SafetyGuard.canonicalPath(file.url) != originalPath {
                items.append(ExecutionItem(source: file.url, action: .trash, sizeInBytes: file.sizeInBytes, risk: .moderate,
                                           reason: "Copia identica di \(displayPath(original.url))"))
            }
        }
        return ExecutionPlan(module: .duplicates, title: "Sposta \(items.count) duplicati nel Cestino",
                             detail: "\(groups.count) gruppi", items: items)
    }

    /// Percorso con `~` al posto della home, per la UI.
    public static func displayPath(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = url.path(percentEncoded: false)
        let homePath = home.path(percentEncoded: false).hasSuffix("/") ? String(home.path(percentEncoded: false).dropLast()) : home.path(percentEncoded: false)
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}
