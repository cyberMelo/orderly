import Foundation

/// Cosa succederà a un file, secondo le regole.
public struct OrganizerProposal: Sendable, Identifiable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Sposta (o rinomina, se la cartella non cambia) esattamente in questo URL.
        case move(to: URL)
        case trash
    }

    /// Un file può avere due proposte alternative (es. "File vecchi" → Cestino, oppure ordinalo):
    /// l'identità include la regola.
    public var id: String { file.url.path(percentEncoded: false) + "#" + (ruleIDs.first?.uuidString ?? "") }
    public let file: FileFacts
    public let ruleIDs: [UUID]
    public let ruleNames: [String]
    public var outcome: Outcome
    /// Destinazione chiesta dalle regole, prima delle correzioni per i nomi già usati.
    public let requested: Outcome
    public let onCollision: CollisionPolicy
    /// `true` se il nome è stato cambiato per non sovrascrivere un altro file.
    public var renamedForCollision: Bool

    public init(file: FileFacts, ruleIDs: [UUID], ruleNames: [String], outcome: Outcome,
                onCollision: CollisionPolicy = .renameUnique, renamedForCollision: Bool = false) {
        self.file = file
        self.ruleIDs = ruleIDs
        self.ruleNames = ruleNames
        self.outcome = outcome
        self.requested = outcome
        self.onCollision = onCollision
        self.renamedForCollision = renamedForCollision
    }

    public var destination: URL? {
        if case .move(let to) = outcome { return to }
        return nil
    }

    /// `true` se cambia solo il nome, non la cartella.
    public var isRenameOnly: Bool {
        guard let destination else { return false }
        return SafetyGuard.canonicalPath(destination.deletingLastPathComponent())
            == SafetyGuard.canonicalPath(file.url.deletingLastPathComponent())
    }
}

/// File lasciato dov'è, con il motivo.
public struct OrganizerSkip: Sendable, Equatable {
    public let file: FileFacts
    public let reason: String
}

/// Risultato di una valutazione delle regole: le proposte da mostrare in Anteprima.
public struct OrganizerPreview: Sendable, Equatable {
    public var proposals: [OrganizerProposal]
    public var skipped: [OrganizerSkip]
    /// File ignorati perché modificati da pochi secondi (forse ancora in scrittura).
    public var waitingFiles: Int

    public init(proposals: [OrganizerProposal] = [], skipped: [OrganizerSkip] = [], waitingFiles: Int = 0) {
        self.proposals = proposals
        self.skipped = skipped
        self.waitingFiles = waitingFiles
    }

    /// Le proposte selezionate all'inizio: quelle delle regole preselezionate, al massimo una per file.
    public func defaultSelection(rules: [OrganizerRule]) -> [OrganizerProposal] {
        let off = Set(rules.filter { !$0.isPreselected }.map(\.id))
        var seen = Set<URL>()
        return proposals.filter { proposal in
            guard let first = proposal.ruleIDs.first, !off.contains(first) else { return false }
            return seen.insert(proposal.file.url).inserted
        }
    }
}

/// Valuta le regole sui file. Non tocca nulla: produce solo proposte.
public struct RuleEngine: Sendable {
    public let home: URL
    public let now: Date
    public let calendar: Calendar

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = .now, calendar: Calendar = .current) {
        self.home = home
        self.now = now
        self.calendar = calendar
    }

    // MARK: - Valutazione

    /// Applica le regole (attive, per priorità) a un file. `nil` se nessuna regola lo riguarda
    /// o se il risultato lascerebbe il file com'è.
    public func evaluate(_ file: FileFacts, rules: [OrganizerRule]) -> OrganizerProposal? {
        let folder = SafetyGuard.canonicalPath(file.url.deletingLastPathComponent())
        var currentFolder = file.url.deletingLastPathComponent()
        var currentName = file.name
        var trashed = false
        var matched: [OrganizerRule] = []

        for rule in rules where rule.enabled {
            let watched = rule.sourceFolders.contains { SafetyGuard.canonicalPath(resolveFolder($0, relativeTo: nil)) == folder }
            guard watched else { continue }
            let current = FileFacts(url: currentFolder.appending(path: currentName), sizeInBytes: file.sizeInBytes,
                                    created: file.created, modified: file.modified, accessed: file.accessed,
                                    added: file.added, lastOpened: file.lastOpened, isScreenCapture: file.isScreenCapture)
            guard matches(current, rule: rule) else { continue }
            matched.append(rule)
            for action in rule.actions {
                switch action.type {
                case .trash:
                    trashed = true
                case .move:
                    guard let destination = action.destination, !destination.isEmpty else { continue }
                    currentFolder = resolveFolder(render(destination, for: current, sanitizeSlashes: false), relativeTo: currentFolder)
                case .rename:
                    guard let pattern = action.pattern, !pattern.isEmpty else { continue }
                    currentName = renamed(currentName, pattern: pattern, facts: current)
                }
                if trashed { break }
            }
            if trashed || rule.stopProcessingAfterMatch { break }
        }

        guard let first = matched.first else { return nil }
        let ids = matched.map(\.id)
        let names = matched.map(\.name)
        if trashed {
            return OrganizerProposal(file: file, ruleIDs: ids, ruleNames: names, outcome: .trash, onCollision: first.onCollision)
        }
        let destination = currentFolder.appending(path: currentName)
        guard SafetyGuard.canonicalPath(destination) != SafetyGuard.canonicalPath(file.url) else { return nil }
        let policy = matched.contains { $0.onCollision == .skip } ? CollisionPolicy.skip : .renameUnique
        return OrganizerProposal(file: file, ruleIDs: ids, ruleNames: names, outcome: .move(to: destination), onCollision: policy)
    }

    public func matches(_ file: FileFacts, rule: OrganizerRule) -> Bool {
        guard !rule.conditions.isEmpty else { return true }
        switch rule.match {
        case .all: return rule.conditions.allSatisfy { matches(file, condition: $0) }
        case .any: return rule.conditions.contains { matches(file, condition: $0) }
        }
    }

    public func matches(_ file: FileFacts, condition: RuleCondition) -> Bool {
        switch condition.type {
        case .extension:
            let ext = FileClassifier.fullExtension(of: file.name)
            let simple = (file.name.lowercased() as NSString).pathExtension
            let wanted = (condition.values ?? []).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
            return wanted.contains(ext) || wanted.contains(simple)
        case .kind:
            guard let kind = condition.kind else { return false }
            return FileClassifier.matches(file, kind: kind)
        case .nameWildcard:
            guard let pattern = condition.pattern else { return false }
            return Self.wildcard(pattern, matches: file.name)
        case .nameRegex:
            guard let pattern = condition.pattern, let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            let range = NSRange(file.name.startIndex..., in: file.name)
            return regex.firstMatch(in: file.name, range: range) != nil
        case .nameContains:
            let lowered = file.name.lowercased()
            return (condition.values ?? []).contains { !$0.isEmpty && lowered.contains($0.lowercased()) }
        case .size:
            if let min = condition.minBytes, file.sizeInBytes < min { return false }
            if let max = condition.maxBytes, file.sizeInBytes > max { return false }
            return true
        case .olderThan, .newerThan:
            guard let days = condition.days, let date = file.date(condition.date ?? .added),
                  let limit = calendar.date(byAdding: .day, value: -days, to: now)
            else { return false }
            return condition.type == .olderThan ? date < limit : date >= limit
        }
    }

    /// Wildcard in stile Finder: `*` qualsiasi sequenza, `?` un carattere. Senza distinzione di maiuscole.
    public static func wildcard(_ pattern: String, matches name: String) -> Bool {
        var regex = "^"
        for character in pattern {
            switch character {
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        regex += "$"
        return name.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Segnaposto

    /// Sostituisce `{year}`, `{month}`, `{day}`, `{ext}`, `{kind}`, `{name}`, `{originalName}`
    /// e formati data come `{yyyy-MM-dd}`. I segnaposto sconosciuti restano com'erano.
    public func render(_ template: String, for file: FileFacts, sanitizeSlashes: Bool = true) -> String {
        let date = file.referenceDate ?? now
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            output += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                output += rest[open...]
                rest = ""
                break
            }
            let token = String(rest[rest.index(after: open)..<close])
            output += value(for: token, file: file, date: date) ?? "{\(token)}"
            rest = rest[rest.index(after: close)...]
        }
        output += rest
        return sanitizeSlashes ? Self.sanitizeFileName(output) : output
    }

    private func value(for token: String, file: FileFacts, date: Date) -> String? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        switch token {
        case "year": return String(parts.year ?? 0)
        case "month": return two(parts.month)
        case "day": return two(parts.day)
        case "ext": return FileClassifier.fullExtension(of: file.name)
        case "kind": return FileClassifier.kind(of: file)?.folderName ?? "Altro"
        case "name": return Self.sanitizeFileName(FileClassifier.baseName(of: file.name))
        case "originalName": return Self.sanitizeFileName(file.name)
        default:
            let allowed = CharacterSet(charactersIn: "yMdHhmsaE-_. ")
            guard !token.isEmpty, token.unicodeScalars.allSatisfy(allowed.contains),
                  token.contains(where: \.isLetter)
            else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = token
            return Self.sanitizeFileName(formatter.string(from: date))
        }
    }

    /// Nuovo nome secondo il modello. Non ripete un prefisso già presente
    /// (rinominare due volte `2026-12-15_foto.jpg` non dà `2026-12-15_2026-12-15_foto.jpg`).
    func renamed(_ name: String, pattern: String, facts: FileFacts) -> String {
        var result = render(pattern, for: facts)
        let usesFullName = pattern.contains("{originalName}")
        let ext = FileClassifier.fullExtension(of: name)
        if !usesFullName, !pattern.contains("{ext}"), !ext.isEmpty,
           FileClassifier.fullExtension(of: result) != ext {
            result += "." + ext
        }
        if let range = pattern.range(of: "{originalName}") ?? pattern.range(of: "{name}") {
            let prefix = render(String(pattern[..<range.lowerBound]), for: facts)
            if !prefix.isEmpty, name.hasPrefix(prefix) { return name }
        }
        guard SafetyLayer.isValidFileName(result) else { return name }
        return result
    }

    static func sanitizeFileName(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    // MARK: - Cartelle

    /// Espande `~` e i percorsi relativi (rispetto alla cartella del file).
    public func resolveFolder(_ path: String, relativeTo base: URL?) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appending(path: String(path.dropFirst(2)), directoryHint: .isDirectory) }
        if path.hasPrefix("/") { return URL(filePath: path, directoryHint: .isDirectory) }
        return (base ?? home).appending(path: path, directoryHint: .isDirectory)
    }
}
