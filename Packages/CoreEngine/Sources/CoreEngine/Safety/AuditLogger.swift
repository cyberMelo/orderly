import Foundation
import SQLite3

/// Registro persistente di tutte le operazioni (SQLite), base della Cronologia e dell'annullamento.
public actor AuditLogger {
    public enum AuditError: Error, LocalizedError {
        case open(String)
        case sqlite(String)

        public var errorDescription: String? {
            switch self {
            case .open(let m): "Impossibile aprire la cronologia: \(m)"
            case .sqlite(let m): "Errore della cronologia: \(m)"
            }
        }
    }

    private let db: OpaquePointer

    public init(databaseURL: URL) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path(percentEncoded: false), &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sconosciuto"
            sqlite3_close(handle)
            throw AuditError.open(message)
        }
        try Self.exec(handle, """
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;
            CREATE TABLE IF NOT EXISTS batches (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                module TEXT NOT NULL,
                title TEXT NOT NULL,
                detail TEXT NOT NULL,
                status TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS entries (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id TEXT NOT NULL REFERENCES batches(id) ON DELETE CASCADE,
                operation TEXT NOT NULL,
                source TEXT NOT NULL,
                destination TEXT,
                bytes INTEGER NOT NULL DEFAULT 0,
                requires_admin INTEGER NOT NULL DEFAULT 0,
                outcome TEXT NOT NULL,
                error TEXT,
                restored INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS entries_batch ON entries(batch_id);
            """)
        // Migrazione: colonna aggiunta dopo la prima versione.
        if !Self.hasColumn(handle, table: "entries", column: "purged") {
            try Self.exec(handle, "ALTER TABLE entries ADD COLUMN purged INTEGER NOT NULL DEFAULT 0;")
        }
        self.db = handle
    }

    isolated deinit {
        sqlite3_close(db)
    }

    // MARK: - Scrittura

    public func beginBatch(for plan: ExecutionPlan) throws {
        try run(
            "INSERT INTO batches (id, created_at, module, title, detail, status) VALUES (?, ?, ?, ?, ?, ?)",
            [.text(plan.id.uuidString), .real(plan.createdAt.timeIntervalSince1970), .text(plan.module.rawValue),
             .text(plan.title), .text(plan.detail), .text(BatchStatus.running.rawValue)]
        )
    }

    @discardableResult
    public func record(
        batchID: UUID,
        operation: EntryOperation,
        source: URL,
        destination: URL?,
        bytes: Int64,
        requiresAdmin: Bool,
        outcome: EntryOutcome,
        error: String? = nil
    ) throws -> Int64 {
        try run(
            """
            INSERT INTO entries (batch_id, operation, source, destination, bytes, requires_admin, outcome, error)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(batchID.uuidString), .text(operation.rawValue), .text(source.path(percentEncoded: false)),
             destination.map { .text($0.path(percentEncoded: false)) } ?? .null, .int(bytes),
             .int(requiresAdmin ? 1 : 0), .text(outcome.rawValue), error.map { .text($0) } ?? .null]
        )
        return sqlite3_last_insert_rowid(db)
    }

    public func setStatus(_ status: BatchStatus, for batchID: UUID) throws {
        try run("UPDATE batches SET status = ? WHERE id = ?", [.text(status.rawValue), .text(batchID.uuidString)])
    }

    /// Segna come eliminati definitivamente gli elementi in quarantena di un batch.
    public func markQuarantinePurged(batchID: UUID) throws {
        try run(
            "UPDATE entries SET purged = 1 WHERE batch_id = ? AND operation = 'quarantine' AND outcome = 'succeeded' AND restored = 0",
            [.text(batchID.uuidString)]
        )
    }

    /// `restoredTo` è dove il file si trova davvero ora: può avere un numero nel nome
    /// se il posto originale era già occupato.
    public func markRestored(entryID: Int64, restoredTo url: URL) throws {
        try run("UPDATE entries SET restored = 1, destination = ? WHERE id = ?",
                [.text(url.path(percentEncoded: false)), .int(entryID)])
    }

    // MARK: - Lettura

    public func batches(limit: Int = 200) throws -> [AuditBatch] {
        try query(
            """
            SELECT b.id, b.created_at, b.module, b.title, b.detail, b.status,
                   COUNT(e.id), COALESCE(SUM(CASE WHEN e.outcome = 'succeeded' THEN e.bytes ELSE 0 END), 0),
                   COALESCE(SUM(CASE WHEN e.operation = 'quarantine' AND e.outcome = 'succeeded'
                                     AND e.restored = 0 AND e.purged = 0 THEN e.bytes ELSE 0 END), 0),
                   COALESCE(SUM(CASE WHEN e.operation = 'quarantine' AND e.outcome = 'succeeded'
                                     AND e.restored = 0 AND e.purged = 0 THEN 1 ELSE 0 END), 0),
                   COALESCE(SUM(CASE WHEN e.outcome = 'succeeded' AND e.restored = 0 AND e.purged = 0
                                     AND e.operation != 'deletePermanently' AND e.destination IS NOT NULL THEN 1 ELSE 0 END), 0)
            FROM batches b LEFT JOIN entries e ON e.batch_id = b.id
            GROUP BY b.id ORDER BY b.created_at DESC LIMIT ?
            """,
            [.int(Int64(limit))]
        ) { row in
            AuditBatch(
                id: UUID(uuidString: row.text(0) ?? "") ?? UUID(),
                createdAt: Date(timeIntervalSince1970: row.real(1)),
                module: OrderlyModule(rawValue: row.text(2) ?? "") ?? .manual,
                title: row.text(3) ?? "",
                detail: row.text(4) ?? "",
                status: BatchStatus(rawValue: row.text(5) ?? "") ?? .failed,
                itemCount: Int(row.int(6)),
                totalBytes: row.int(7),
                quarantinedBytes: row.int(8),
                quarantinedCount: Int(row.int(9)),
                restorableCount: Int(row.int(10))
            )
        }
    }

    /// Spazio liberato dal momento indicato: elementi cestinati, messi in quarantena o eliminati
    /// e non ripristinati. Gli spostamenti di Ordina File non contano.
    public func bytesFreed(since date: Date) throws -> Int64 {
        try query(
            """
            SELECT COALESCE(SUM(e.bytes), 0) FROM entries e JOIN batches b ON b.id = e.batch_id
            WHERE b.created_at >= ? AND e.outcome = 'succeeded' AND e.restored = 0
              AND e.operation IN ('trash', 'quarantine', 'deletePermanently')
            """,
            [.real(date.timeIntervalSince1970)]
        ) { $0.int(0) }.first ?? 0
    }

    /// Percorsi (originale ed effettivo) dei file riportati indietro dalla Cronologia:
    /// l'ordine automatico non deve spostarli di nuovo.
    public func restoredSources() throws -> Set<String> {
        Set(try query(
            """
            SELECT source FROM entries WHERE restored = 1
            UNION SELECT destination FROM entries WHERE restored = 1 AND destination IS NOT NULL
            """, []
        ) { $0.text(0) ?? "" })
    }

    public func batch(id: UUID) throws -> AuditBatch? {
        try batches(limit: Int.max).first { $0.id == id }
    }

    public func entries(batchID: UUID) throws -> [AuditEntry] {
        try query(
            """
            SELECT id, batch_id, operation, source, destination, bytes, requires_admin, outcome, error, restored, purged
            FROM entries WHERE batch_id = ? ORDER BY id ASC
            """,
            [.text(batchID.uuidString)]
        ) { row in
            AuditEntry(
                id: row.int(0),
                batchID: UUID(uuidString: row.text(1) ?? "") ?? batchID,
                operation: EntryOperation(rawValue: row.text(2) ?? "") ?? .move,
                source: row.text(3) ?? "",
                destination: row.text(4),
                bytes: row.int(5),
                requiresAdmin: row.int(6) != 0,
                outcome: EntryOutcome(rawValue: row.text(7) ?? "") ?? .failed,
                errorMessage: row.text(8),
                restored: row.int(9) != 0,
                purged: row.int(10) != 0
            )
        }
    }

    // MARK: - SQLite

    enum Value {
        case text(String)
        case int(Int64)
        case real(Double)
        case null
    }

    struct Row {
        let statement: OpaquePointer
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(statement, i) else { return nil }
            return String(cString: c)
        }
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func real(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    }

    private static func hasColumn(_ db: OpaquePointer, table: String, column: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1), String(cString: name) == column { return true }
        }
        return false
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "sconosciuto"
            sqlite3_free(error)
            throw AuditError.sqlite(message)
        }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw AuditError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let s): sqlite3_bind_text(statement, index, s, -1, transient)
            case .int(let i): sqlite3_bind_int64(statement, index, i)
            case .real(let d): sqlite3_bind_double(statement, index, d)
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ values: [Value]) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw AuditError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func query<T>(_ sql: String, _ values: [Value], map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var results: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                results.append(map(Row(statement: statement)))
            } else if code == SQLITE_DONE {
                break
            } else {
                throw AuditError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        return results
    }
}
