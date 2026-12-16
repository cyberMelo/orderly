import Foundation

public enum BatchStatus: String, Sendable, Codable {
    case running
    case completed
    case partial
    case failed
    case undone
    case partiallyUndone
}

public enum EntryOperation: String, Sendable, Codable {
    case move
    case rename
    case trash
    case quarantine
    case deletePermanently
}

public enum EntryOutcome: String, Sendable, Codable {
    case succeeded
    case failed
    case skipped
}

/// Un'operazione eseguita (o tentata) dentro un batch.
public struct AuditEntry: Sendable, Identifiable, Equatable {
    public let id: Int64
    public let batchID: UUID
    public let operation: EntryOperation
    public let source: String
    /// Dove si trova ora l'elemento: cartella di destinazione, Cestino o quarantena.
    public let destination: String?
    public let bytes: Int64
    public let requiresAdmin: Bool
    public let outcome: EntryOutcome
    public let errorMessage: String?
    public let restored: Bool
    /// Eliminato definitivamente svuotando la quarantena.
    public let purged: Bool

    /// Si può ancora riportare dov'era.
    public var isRestorable: Bool {
        outcome == .succeeded && !restored && !purged && operation != .deletePermanently && destination != nil
    }
}

/// Un gruppo di operazioni confermate insieme dall'utente.
public struct AuditBatch: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let module: OrderlyModule
    public let title: String
    public let detail: String
    public let status: BatchStatus
    public let itemCount: Int
    public let totalBytes: Int64
    /// Elementi ancora nella quarantena di Orderly (non ripristinati né eliminati).
    public let quarantinedBytes: Int64
    public let quarantinedCount: Int
    /// Elementi che "Annulla e ripristina" può ancora riportare indietro.
    public let restorableCount: Int

    public var isRestorable: Bool { restorableCount > 0 }
}
