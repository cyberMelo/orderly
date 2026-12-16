import Foundation

/// Il modulo che ha prodotto un piano (serve per la Cronologia).
public enum OrderlyModule: String, Sendable, Codable, CaseIterable {
    case organizer
    case duplicates
    case cleaner
    case uninstaller
    case orphans
    case startup
    case manual

    /// Nome mostrato all'utente.
    public var displayName: String {
        switch self {
        case .organizer: "Ordina File"
        case .duplicates: "Duplicati"
        case .cleaner: "Pulizia Disco"
        case .uninstaller: "Disinstalla App"
        case .orphans: "Residui orfani"
        case .startup: "Avvio"
        case .manual: "Manuale"
        }
    }
}

/// Livello di rischio di una singola voce, usato dalla UI per colori e preselezione.
public enum RiskLevel: String, Sendable, Codable, CaseIterable {
    case safe
    case moderate
    case developer
    case high
}

/// Cosa fare su un file. Il SafetyLayer è l'unico punto che esegue queste azioni.
public enum ExecutionAction: Sendable, Equatable, Codable {
    /// Sposta il file esattamente in questo URL (nome finale incluso).
    /// Se esiste già qualcosa, il SafetyLayer sceglie un nome libero: non sovrascrive mai.
    case move(to: URL)
    /// Rinomina nella stessa cartella. Il nome non può contenere "/".
    case rename(to: String)
    /// Sposta nel Cestino. Per le voci che richiedono la password finisce
    /// nella cartella di quarantena di Orderly, sempre ripristinabile.
    case trash
    /// Eliminazione definitiva: solo dove tecnicamente obbligatorio. Non annullabile.
    case deletePermanently
}

/// Una voce del piano: un file o una cartella su cui agire.
public struct ExecutionItem: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let source: URL
    public let action: ExecutionAction
    public let sizeInBytes: Int64
    public let risk: RiskLevel
    /// Spiegazione leggibile del perché questa voce è nel piano.
    public let reason: String
    /// `true` per i percorsi fuori dalla home (es. /Library) che richiedono la password.
    public let requiresAdmin: Bool

    public init(
        id: UUID = UUID(),
        source: URL,
        action: ExecutionAction,
        sizeInBytes: Int64 = 0,
        risk: RiskLevel = .safe,
        reason: String,
        requiresAdmin: Bool = false
    ) {
        self.id = id
        self.source = source
        self.action = action
        self.sizeInBytes = sizeInBytes
        self.risk = risk
        self.reason = reason
        self.requiresAdmin = requiresAdmin
    }

    /// Destinazione prevista (prima di eventuali rinomine per collisione).
    public var plannedDestination: URL? {
        switch action {
        case .move(let to): to
        case .rename(let name): source.deletingLastPathComponent().appending(path: name)
        case .trash, .deletePermanently: nil
        }
    }
}

/// Piano immutabile: nessun file viene toccato finché l'utente non lo conferma.
public struct ExecutionPlan: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let module: OrderlyModule
    public let title: String
    public let detail: String
    public let createdAt: Date
    public let items: [ExecutionItem]

    public init(
        id: UUID = UUID(),
        module: OrderlyModule,
        title: String,
        detail: String = "",
        createdAt: Date = .now,
        items: [ExecutionItem]
    ) {
        self.id = id
        self.module = module
        self.title = title
        self.detail = detail
        self.createdAt = createdAt
        self.items = items
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeInBytes } }
    public var requiresAdmin: Bool { items.contains { $0.requiresAdmin } }
    public var isUndoable: Bool { !items.contains { $0.action == .deletePermanently } }
}
