import Foundation

/// Come combinare le condizioni di una regola.
public enum MatchMode: String, Codable, Sendable, CaseIterable {
    /// Tutte le condizioni devono essere vere.
    case all
    /// Basta una condizione vera.
    case any
}

/// Quale data del file usare nelle condizioni sull'età.
public enum FileDateAttribute: String, Codable, Sendable, CaseIterable {
    case created
    case modified
    case accessed
    /// Quando il file è arrivato nella cartella (es. data di download).
    case added
    /// L'ultima volta che il file è stato usato: aperto, scaricato o modificato.
    case lastUsed

    public var displayName: String {
        switch self {
        case .lastUsed: "usato"
        case .created: "creato"
        case .modified: "modificato"
        case .accessed: "aperto"
        case .added: "aggiunto"
        }
    }
}

/// Famiglie di file riconosciute dalle regole.
public enum FileKind: String, Codable, Sendable, CaseIterable {
    case image
    case screenshot
    case pdf
    case document
    case spreadsheet
    case presentation
    case archive
    case installer
    case video
    case audio

    public var displayName: String {
        switch self {
        case .image: "immagine"
        case .screenshot: "screenshot"
        case .pdf: "PDF"
        case .document: "documento"
        case .spreadsheet: "foglio di calcolo"
        case .presentation: "presentazione"
        case .archive: "archivio compresso"
        case .installer: "installer"
        case .video: "video"
        case .audio: "audio"
        }
    }

    /// Nome usato nel segnaposto `{kind}` (cartelle in italiano).
    public var folderName: String {
        switch self {
        case .image: "Immagini"
        case .screenshot: "Screenshot"
        case .pdf: "PDF"
        case .document: "Documenti"
        case .spreadsheet: "Fogli di calcolo"
        case .presentation: "Presentazioni"
        case .archive: "Archivi"
        case .installer: "Installer"
        case .video: "Video"
        case .audio: "Audio"
        }
    }
}

/// Una condizione. Struttura piatta per avere un rules.json leggibile e modificabile a mano:
/// si usano solo i campi che servono al `type`.
public struct RuleCondition: Codable, Sendable, Equatable {
    public enum ConditionType: String, Codable, Sendable, CaseIterable {
        /// `values`: estensioni senza punto (es. "pdf", "tar.gz").
        case `extension`
        /// `kind`: famiglia di file.
        case kind
        /// `pattern`: wildcard (`*`, `?`) sul nome, senza distinzione di maiuscole.
        case nameWildcard
        /// `pattern`: espressione regolare sul nome.
        case nameRegex
        /// `values`: parole che il nome deve contenere (una qualsiasi), senza distinzione di maiuscole.
        case nameContains
        /// `minBytes` e/o `maxBytes`.
        case size
        /// `date` + `days`: il file è più vecchio di N giorni.
        case olderThan
        /// `date` + `days`: il file è più recente di N giorni.
        case newerThan
    }

    public var type: ConditionType
    public var values: [String]?
    public var kind: FileKind?
    public var pattern: String?
    public var minBytes: Int64?
    public var maxBytes: Int64?
    public var date: FileDateAttribute?
    public var days: Int?

    public init(type: ConditionType, values: [String]? = nil, kind: FileKind? = nil, pattern: String? = nil,
                minBytes: Int64? = nil, maxBytes: Int64? = nil, date: FileDateAttribute? = nil, days: Int? = nil) {
        self.type = type
        self.values = values
        self.kind = kind
        self.pattern = pattern
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.date = date
        self.days = days
    }

    public static func extensions(_ values: [String]) -> RuleCondition { .init(type: .extension, values: values) }
    public static func kind(_ kind: FileKind) -> RuleCondition { .init(type: .kind, kind: kind) }
    public static func nameWildcard(_ pattern: String) -> RuleCondition { .init(type: .nameWildcard, pattern: pattern) }
    public static func nameRegex(_ pattern: String) -> RuleCondition { .init(type: .nameRegex, pattern: pattern) }
    public static func nameContains(_ words: [String]) -> RuleCondition { .init(type: .nameContains, values: words) }
    public static func size(min: Int64? = nil, max: Int64? = nil) -> RuleCondition { .init(type: .size, minBytes: min, maxBytes: max) }
    public static func olderThan(_ days: Int, _ date: FileDateAttribute = .added) -> RuleCondition { .init(type: .olderThan, date: date, days: days) }
    public static func newerThan(_ days: Int, _ date: FileDateAttribute = .added) -> RuleCondition { .init(type: .newerThan, date: date, days: days) }

    /// Descrizione in italiano semplice, per la vista Regole.
    public var summary: String {
        switch type {
        case .extension:
            return "estensione " + (values ?? []).map { ".\($0)" }.joined(separator: ", ")
        case .kind:
            return "è un file \(kind?.displayName ?? "?")"
        case .nameWildcard:
            return "il nome corrisponde a \"\(pattern ?? "")\""
        case .nameRegex:
            return "il nome corrisponde all'espressione /\(pattern ?? "")/"
        case .nameContains:
            return "il nome contiene " + (values ?? []).map { "\"\($0)\"" }.joined(separator: " o ")
        case .size:
            let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
            switch (minBytes, maxBytes) {
            case let (min?, max?): return "pesa tra \(fmt(min)) e \(fmt(max))"
            case let (min?, nil): return "pesa più di \(fmt(min))"
            case let (nil, max?): return "pesa meno di \(fmt(max))"
            default: return "qualsiasi dimensione"
            }
        case .olderThan:
            return "\((date ?? .added).displayName) più di \(days ?? 0) giorni fa"
        case .newerThan:
            return "\((date ?? .added).displayName) negli ultimi \(days ?? 0) giorni"
        }
    }
}

/// Cosa fare con i file che rispettano la regola.
public struct RuleAction: Codable, Sendable, Equatable {
    public enum ActionType: String, Codable, Sendable, CaseIterable {
        /// `destination`: cartella, con segnaposto (`~/Documents/Fatture/{year}`).
        case move
        /// `pattern`: nuovo nome, con segnaposto (`{yyyy-MM-dd}_{originalName}`).
        case rename
        /// Sposta nel Cestino.
        case trash
    }

    public var type: ActionType
    public var destination: String?
    public var pattern: String?

    public init(type: ActionType, destination: String? = nil, pattern: String? = nil) {
        self.type = type
        self.destination = destination
        self.pattern = pattern
    }

    public static func move(to destination: String) -> RuleAction { .init(type: .move, destination: destination) }
    public static func rename(_ pattern: String) -> RuleAction { .init(type: .rename, pattern: pattern) }
    public static let trash = RuleAction(type: .trash)

    public var summary: String {
        switch type {
        case .move: "sposta in \(destination ?? "?")"
        case .rename: "rinomina in \"\(pattern ?? "?")\""
        case .trash: "sposta nel Cestino"
        }
    }
}

/// Cosa fare se la destinazione è già occupata. Mai sovrascrivere.
public enum CollisionPolicy: String, Codable, Sendable, CaseIterable {
    /// Aggiunge un suffisso: `fattura (1).pdf`.
    case renameUnique
    /// Lascia il file dov'è.
    case skip
}

/// Una regola "Se... Allora...".
public struct OrganizerRule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// Ordine di valutazione: 1 viene prima.
    public var priority: Int
    /// Cartelle controllate (accetta `~`). Solo il primo livello, non le sottocartelle.
    public var sourceFolders: [String]
    public var match: MatchMode
    public var conditions: [RuleCondition]
    /// Azioni in ordine. `move` e `rename` si combinano; `trash` esclude le altre.
    public var actions: [RuleAction]
    public var stopProcessingAfterMatch: Bool
    public var onCollision: CollisionPolicy
    /// `false`: in Anteprima i file di questa regola partono deselezionati (es. "File vecchi").
    /// Assente nel JSON = selezionati.
    public var preselected: Bool?

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        priority: Int,
        sourceFolders: [String],
        match: MatchMode = .all,
        conditions: [RuleCondition],
        actions: [RuleAction],
        stopProcessingAfterMatch: Bool = true,
        onCollision: CollisionPolicy = .renameUnique,
        preselected: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.priority = priority
        self.sourceFolders = sourceFolders
        self.match = match
        self.conditions = conditions
        self.actions = actions
        self.stopProcessingAfterMatch = stopProcessingAfterMatch
        self.onCollision = onCollision
        self.preselected = preselected
    }

    public var isPreselected: Bool { preselected ?? true }

    public var conditionSummary: String {
        guard !conditions.isEmpty else { return "qualsiasi file" }
        return conditions.map(\.summary).joined(separator: match == .all ? " e " : " oppure ")
    }

    public var actionSummary: String {
        actions.map(\.summary).joined(separator: ", poi ")
    }

    public var foldersSummary: String {
        sourceFolders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
    }
}

/// Il contenuto di rules.json.
public struct RuleSet: Codable, Sendable, Equatable {
    public var version: Int
    public var rules: [OrganizerRule]

    /// Versione attuale del formato; le versioni precedenti vengono aggiornate in `RuleStore.load`.
    public static let currentVersion = 3

    public init(version: Int = RuleSet.currentVersion, rules: [OrganizerRule]) {
        self.version = version
        self.rules = rules
    }

    /// Regole attive in ordine di priorità.
    public var activeRules: [OrganizerRule] {
        rules.filter(\.enabled).sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }
    }

    /// Proposta di cestinare ciò che non si usa da mesi, prima di ordinarlo.
    /// Parte deselezionata: è l'utente a scegliere cosa buttare.
    public static func oldFilesRule(priority: Int = 1) -> OrganizerRule {
        OrganizerRule(
            name: "File vecchi",
            priority: priority,
            sourceFolders: ["~/Downloads", "~/Desktop"],
            conditions: [.olderThan(180, .lastUsed)],
            actions: [.trash],
            preselected: false
        )
    }

    /// Aggiorna un rules.json di una versione precedente. Non tocca le regole dell'utente.
    public func migrated() -> RuleSet {
        var copy = self
        if copy.version < 2, !copy.rules.contains(where: { $0.name == "File vecchi" }) {
            for index in copy.rules.indices { copy.rules[index].priority += 1 }
            copy.rules.insert(Self.oldFilesRule(priority: 1), at: 0)
        }
        if copy.version < 3 {
            // Regole nate dall'analisi di Download (16 dic 2026): si aggiungono in coda, non preselezionate.
            let names = Set(copy.rules.map(\.name))
            var next = (copy.rules.map(\.priority).max() ?? 0) + 1
            for rule in Self.downloadRules(startingAt: next) where !names.contains(rule.name) {
                var rule = rule
                rule.priority = next
                next += 1
                copy.rules.append(rule)
            }
        }
        copy.version = Self.currentVersion
        return copy
    }

    /// Regole per i file tipici di Download. Partono deselezionate: si controllano in Anteprima
    /// e il monitoraggio automatico non le applica (usa solo le regole preselezionate).
    public static func downloadRules(startingAt first: Int) -> [OrganizerRule] {
        let downloads = ["~/Downloads"]
        let definitions: [(String, [RuleCondition], [RuleAction])] = [
            ("Residui di Word", [.nameRegex(#"^~\$"#), .olderThan(7, .added)], [.trash]),
            ("Banca e fisco",
             [.extensions(["pdf", "csv"]),
              .nameRegex(#"(?i)(^bonifico|^coordinate_conto|coordinate bancarie|bollettino|benestare|^dettaglio_investimenti|stampadisposizione|(^|[^a-z])(isee|cu20\d\d|cuk_)|ritenuta)"#)],
             [.move(to: "~/Documents/Banca e fisco/{year}")]),
            ("Foto e video WhatsApp",
             [.extensions(["jpg", "jpeg", "png", "mp4", "mov"]), .nameRegex(#"(?i)(whatsapp (image|video)|video whatsapp|-WA\d{4})"#)],
             [.move(to: "~/Pictures/WhatsApp/{year}")]),
            ("Scansioni",
             [.extensions(["pdf", "jpg", "jpeg"]), .nameRegex(#"(?i)^(camscanner|scan_\d|ccf_\d|img\d{8}_|image to pdf)"#)],
             [.move(to: "~/Documents/Scansioni/{year}")]),
            ("Contratti e CV",
             [.extensions(["pdf", "doc", "docx", "odt", "rtf", "txt", "pages"]),
              .nameRegex(#"(?i)((^|[^a-z])(cv|curriculum)([^a-z]|$)|contratt|lettera intesa|incarico professionale|polizza)"#)],
             [.move(to: "~/Documents/Contratti e CV")]),
            ("Scuola e tesi",
             [.extensions(["pdf", "doc", "docx", "odt", "ppt", "pptx"]),
              .nameRegex(#"(?i)(tesi([^a-z]|$)|piano_di_studio|progettazione|tirocinio|libretto|sociogramma|master)"#)],
             [.move(to: "~/Documents/Scuola")]),
            ("Moduli e deleghe",
             [.extensions(["pdf", "doc", "docx"]),
              .nameRegex(#"(?i)(modulo|allegato|dichiarazione|informativa|liberatoria|delega|autorizzazione|domanda|iscrizione)"#)],
             [.move(to: "~/Documents/Moduli")]),
            ("Registri e calendari",
             [.extensions(["pdf", "doc", "docx", "xls", "xlsx"]), .nameRegex(#"(?i)(registro|timesheet|calendario)"#)],
             [.move(to: "~/Documents/Registri/{year}")]),
            ("Altre immagini", [.kind(.image)], [.move(to: "~/Pictures/Da Download/{year}")]),
            ("Video da Download", [.kind(.video)], [.move(to: "~/Movies/Da Download")]),
            ("Audio da Download", [.kind(.audio)], [.move(to: "~/Music/Da Download")]),
        ]
        return definitions.enumerated().map { index, definition in
            OrganizerRule(name: definition.0, priority: first + index, sourceFolders: downloads,
                          conditions: definition.1, actions: definition.2, preselected: false)
        }
    }

    /// Preset iniziali.
    public static var presets: RuleSet {
        RuleSet(rules: [
            oldFilesRule(priority: 1),
            OrganizerRule(
                name: "Fatture PDF",
                priority: 2,
                sourceFolders: ["~/Downloads", "~/Desktop"],
                conditions: [.kind(.pdf), .nameRegex("(?i)(fattur|invoice|ricevut|receipt|bolletta)")],
                actions: [.move(to: "~/Documents/Fatture/{year}")]
            ),
            OrganizerRule(
                name: "Screenshot",
                priority: 3,
                sourceFolders: ["~/Desktop", "~/Downloads"],
                conditions: [.kind(.screenshot)],
                actions: [.move(to: "~/Pictures/Screenshots/{year}-{month}")]
            ),
            OrganizerRule(
                name: "Archivi compressi",
                priority: 4,
                sourceFolders: ["~/Downloads"],
                conditions: [.extensions(["zip", "rar", "7z", "tar.gz", "tgz", "tar", "gz", "bz2", "xz"])],
                actions: [.move(to: "~/Downloads/Archivi")]
            ),
            OrganizerRule(
                name: "Vecchi installer",
                priority: 5,
                sourceFolders: ["~/Downloads", "~/Desktop"],
                conditions: [.extensions(["dmg", "pkg", "mpkg"]), .olderThan(7, .added)],
                actions: [.trash]
            ),
        ] + downloadRules(startingAt: 6))
    }
}

/// Lettura e scrittura di `~/Library/Application Support/Orderly/rules.json`.
public enum RuleStore {
    public static func fileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        OrderlyPaths.supportDirectory(home: home).appending(path: "rules.json")
    }

    /// Legge le regole. Se il file non esiste lo crea con i preset.
    /// Se il file esiste ma non è valido lancia un errore (non lo sovrascrive mai).
    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> RuleSet {
        let url = fileURL(home: home)
        guard FileSystem.itemExists(at: url) else {
            let presets = RuleSet.presets
            try save(presets, home: home)
            return presets
        }
        let stored = try JSONDecoder().decode(RuleSet.self, from: Data(contentsOf: url))
        guard stored.version < RuleSet.currentVersion else { return stored }
        let migrated = stored.migrated()
        try save(migrated, home: home)
        return migrated
    }

    public enum StoreError: Error, LocalizedError, Equatable {
        /// Il file è cambiato su disco dopo l'ultima lettura (es. modificato a mano in TextEdit).
        case changedOnDisk

        public var errorDescription: String? {
            switch self {
            case .changedOnDisk: "rules.json è stato modificato fuori da Orderly. L'ho ricaricato: ripeti la modifica."
            }
        }
    }

    public static func backupURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        fileURL(home: home).appendingPathExtension("bak")
    }

    /// Contenuto attuale del file su disco (`nil` se non esiste).
    public static func currentData(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Data? {
        try? Data(contentsOf: fileURL(home: home))
    }

    /// Copie con data, per le modifiche grosse (ripristino dei preset, eliminazione di una regola).
    public static func datedBackups(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let folder = fileURL(home: home).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("rules-") && $0.hasSuffix(".json") }.sorted().map { folder.appending(path: $0) }
    }

    public static let datedBackupLimit = 10

    /// Salva le regole. Prima copia il file attuale in `rules.json.bak`.
    /// Con `expecting`, rifiuta di salvare se il file su disco non è più quello letto
    /// (così non si cancellano modifiche fatte a mano).
    @discardableResult
    public static func save(
        _ ruleSet: RuleSet,
        expecting previous: Data? = nil,
        datedBackup: Bool = false,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Data {
        let url = fileURL(home: home)
        let current = currentData(home: home)
        if let previous, current != previous { throw StoreError.changedOnDisk }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let current {
            try current.write(to: backupURL(home: home), options: .atomic)
            if datedBackup {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd-HHmmss"
                let dated = url.deletingLastPathComponent().appending(path: "rules-\(formatter.string(from: .now)).json")
                try current.write(to: dated, options: .atomic)
                // Si tengono solo le ultime copie con data.
                for old in datedBackups(home: home).dropLast(datedBackupLimit) {
                    try? FileManager.default.removeItem(at: old)
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(ruleSet)
        try data.write(to: url, options: .atomic)
        return data
    }
}
