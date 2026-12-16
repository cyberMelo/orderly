import Foundation

/// Esito dell'esecuzione di un piano.
public struct BatchResult: Sendable, Equatable {
    public struct Failure: Sendable, Equatable {
        public let source: URL
        public let message: String
    }

    public let batchID: UUID
    public let status: BatchStatus
    public let succeeded: Int
    public let skipped: Int
    public let failures: [Failure]
    public let bytesProcessed: Int64
}

/// Esito di un annullamento.
public struct UndoResult: Sendable, Equatable {
    public let batchID: UUID
    public let restored: Int
    public let failures: [String]
    public let status: BatchStatus
}

/// L'unico punto di Orderly che sposta, rinomina, cestina o elimina file.
/// Modello: Piano → Anteprima → Conferma → `execute`. Tutto finisce nel registro ed è annullabile.
public actor SafetyLayer {
    public enum SafetyLayerError: Error, LocalizedError {
        case batchNotFound(UUID)

        public var errorDescription: String? {
            switch self {
            case .batchNotFound(let id): "Operazione \(id.uuidString) non trovata nella Cronologia."
            }
        }
    }

    private let safetyGuard: SafetyGuard
    private let audit: AuditLogger
    private let trasher: any Trashing
    private let privileged: any PrivilegedExecuting
    private let quarantineRoot: URL

    public init(
        safetyGuard: SafetyGuard = SafetyGuard(),
        audit: AuditLogger,
        trasher: any Trashing = TrashManager(),
        privileged: any PrivilegedExecuting = PrivilegedRunner(),
        quarantineRoot: URL = OrderlyPaths.quarantineDirectory()
    ) {
        self.safetyGuard = safetyGuard
        self.audit = audit
        self.trasher = trasher
        self.privileged = privileged
        self.quarantineRoot = quarantineRoot
    }

    // MARK: - Esecuzione

    public func execute(_ plan: ExecutionPlan) async throws -> BatchResult {
        try await audit.beginBatch(for: plan)
        do {
            return try await executeRecorded(plan)
        } catch {
            // Se il registro fallisce a metà, il batch non resta "in corso" per sempre.
            try? await audit.setStatus(.partial, for: plan.id)
            throw error
        }
    }

    private func executeRecorded(_ plan: ExecutionPlan) async throws -> BatchResult {
        Log.safety.notice("Avvio batch \(plan.id.uuidString, privacy: .public): \(plan.items.count) voci")

        var succeeded = 0
        var skipped = 0
        var failures: [BatchResult.Failure] = []
        var bytes: Int64 = 0

        // 1. Voci normali, una alla volta.
        for item in plan.items where !item.requiresAdmin {
            if Task.isCancelled {
                skipped += 1
                try await audit.record(batchID: plan.id, operation: operation(for: item), source: item.source,
                                       destination: nil, bytes: item.sizeInBytes, requiresAdmin: false,
                                       outcome: .skipped, error: "Annullato")
                continue
            }
            do {
                let destination = try perform(item)
                try await audit.record(batchID: plan.id, operation: operation(for: item), source: item.source,
                                       destination: destination, bytes: item.sizeInBytes, requiresAdmin: false,
                                       outcome: .succeeded)
                succeeded += 1
                bytes += item.sizeInBytes
            } catch {
                let message = error.localizedDescription
                failures.append(.init(source: item.source, message: message))
                try await audit.record(batchID: plan.id, operation: operation(for: item), source: item.source,
                                       destination: nil, bytes: item.sizeInBytes, requiresAdmin: false,
                                       outcome: .failed, error: message)
            }
        }

        // 2. Voci che richiedono la password: un solo dialogo per tutte.
        let adminItems = plan.items.filter(\.requiresAdmin)
        if !adminItems.isEmpty {
            let outcome = await performAdmin(adminItems, batchID: plan.id)
            for (item, result) in outcome {
                switch result {
                case .success(let destination):
                    try await audit.record(batchID: plan.id, operation: .quarantine, source: item.source,
                                           destination: destination, bytes: item.sizeInBytes, requiresAdmin: true,
                                           outcome: .succeeded)
                    succeeded += 1
                    bytes += item.sizeInBytes
                case .failure(let error):
                    let cancelled = (error as? PrivilegedError) == .cancelledByUser
                    if cancelled { skipped += 1 } else {
                        failures.append(.init(source: item.source, message: error.localizedDescription))
                    }
                    try await audit.record(batchID: plan.id, operation: .quarantine, source: item.source,
                                           destination: nil, bytes: item.sizeInBytes, requiresAdmin: true,
                                           outcome: cancelled ? .skipped : .failed, error: error.localizedDescription)
                }
            }
        }

        let status: BatchStatus = switch (succeeded, failures.count + skipped) {
        case (_, 0): .completed
        case (0, _): .failed
        default: .partial
        }
        try await audit.setStatus(status, for: plan.id)
        Log.safety.notice("Batch \(plan.id.uuidString, privacy: .public) concluso: \(status.rawValue, privacy: .public)")
        return BatchResult(batchID: plan.id, status: status, succeeded: succeeded, skipped: skipped,
                           failures: failures, bytesProcessed: bytes)
    }

    private func operation(for item: ExecutionItem) -> EntryOperation {
        switch item.action {
        case .move: .move
        case .rename: .rename
        case .trash: item.requiresAdmin ? .quarantine : .trash
        case .deletePermanently: .deletePermanently
        }
    }

    /// Esegue una voce senza privilegi. Restituisce dove si trova ora l'elemento.
    private func perform(_ item: ExecutionItem) throws -> URL? {
        try safetyGuard.validate(item.source)
        guard FileSystem.itemExists(at: item.source) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.source.path(percentEncoded: false)])
        }
        let fm = FileManager.default
        switch item.action {
        case .move(let target):
            return try moveSafely(item.source, to: target)
        case .rename(let name):
            guard Self.isValidFileName(name) else {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: name])
            }
            return try moveSafely(item.source, to: item.source.deletingLastPathComponent().appending(path: name))
        case .trash:
            return try trasher.trash(item.source)
        case .deletePermanently:
            try fm.removeItem(at: item.source)
            return nil
        }
    }

    /// Sposta senza mai sovrascrivere: se la destinazione è occupata sceglie `nome (1).ext`.
    private func moveSafely(_ source: URL, to target: URL) throws -> URL {
        let destination = FileSystem.availableURL(for: target)
        try safetyGuard.validate(destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    /// Le voci in /Library e simili vanno nella quarantena di Orderly con un solo dialogo password.
    private func performAdmin(_ items: [ExecutionItem], batchID: UUID) async -> [(ExecutionItem, Result<URL, any Error>)] {
        let batchFolder = quarantineRoot.appending(path: batchID.uuidString, directoryHint: .isDirectory)
        var results: [(ExecutionItem, Result<URL, any Error>)] = []
        var commands: [PrivilegedCommand] = [.makeDirectory(batchFolder)]
        var planned: [(ExecutionItem, URL)] = []

        for (index, item) in items.enumerated() {
            do {
                guard item.action == .trash else {
                    throw PrivilegedError.failed("Con la password Orderly può solo mettere in quarantena.")
                }
                try safetyGuard.validate(item.source)
                guard FileSystem.itemExists(at: item.source) else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.source.path(percentEncoded: false)])
                }
                let destination = batchFolder.appending(path: "\(index + 1)-\(item.source.lastPathComponent)")
                commands.append(.move(from: item.source, to: destination))
                planned.append((item, destination))
            } catch {
                results.append((item, .failure(error)))
            }
        }
        guard !planned.isEmpty else { return results }

        var runError: (any Error)?
        do {
            try await privileged.run(commands, prompt: "Orderly deve spostare \(planned.count) elementi di sistema nella quarantena.")
        } catch {
            runError = error
        }
        // Anche se il comando si è fermato a metà, ciò che è già in quarantena va registrato come riuscito:
        // altrimenti non si potrebbe più ripristinare dalla Cronologia.
        for (item, destination) in planned {
            if FileSystem.itemExists(at: destination), !FileSystem.itemExists(at: item.source) {
                results.append((item, .success(destination)))
            } else {
                results.append((item, .failure(runError ?? PrivilegedError.failed("Elemento non trovato in quarantena."))))
            }
        }
        return results
    }

    static func isValidFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    // MARK: - Snapshot APFS

    /// Elimina snapshot locali di Time Machine (definitivo, con password). Registrato nella Cronologia.
    public func deleteSnapshots(_ snapshots: [LocalSnapshot]) async throws -> BatchResult {
        let valid = snapshots.filter { APFSSnapshotManager.isValidToken($0.dateToken) }
        let plan = ExecutionPlan(module: .cleaner, title: "Snapshot locali di Time Machine",
                                 detail: "\(valid.count) snapshot", items: [])
        try await audit.beginBatch(for: plan)
        var failures: [BatchResult.Failure] = []
        var succeeded = 0
        do {
            try await privileged.run(valid.map { .deleteLocalSnapshot($0.dateToken) },
                                     prompt: "Orderly deve eliminare \(valid.count) snapshot locali di Time Machine.")
        } catch {
            failures = valid.map { .init(source: URL(filePath: "/" + $0.name), message: error.localizedDescription) }
        }
        let remaining = Set(((try? APFSSnapshotManager.list()) ?? []).map(\.dateToken))
        for snapshot in valid {
            let deleted = !remaining.contains(snapshot.dateToken)
            if deleted { succeeded += 1 }
            try await audit.record(batchID: plan.id, operation: .deletePermanently, source: URL(filePath: "/" + snapshot.name),
                                   destination: nil, bytes: 0, requiresAdmin: true,
                                   outcome: deleted ? .succeeded : .failed,
                                   error: deleted ? nil : (failures.first?.message ?? "Snapshot ancora presente"))
        }
        if failures.isEmpty {
            failures = valid.filter { remaining.contains($0.dateToken) }
                .map { .init(source: URL(filePath: "/" + $0.name), message: "Snapshot ancora presente") }
        } else if succeeded > 0 {
            failures = valid.filter { remaining.contains($0.dateToken) }
                .map { .init(source: URL(filePath: "/" + $0.name), message: failures[0].message) }
        }
        let status: BatchStatus = failures.isEmpty ? .completed : (succeeded > 0 ? .partial : .failed)
        try await audit.setStatus(status, for: plan.id)
        return BatchResult(batchID: plan.id, status: status, succeeded: succeeded, skipped: 0, failures: failures, bytesProcessed: 0)
    }

    // MARK: - Quarantena

    /// Elimina definitivamente ciò che un batch ha messo in quarantena (serve la password: i file sono di root).
    /// Dopo, quegli elementi non sono più ripristinabili.
    public func purgeQuarantine(batchID: UUID) async throws -> Int64 {
        guard let batch = try await audit.batch(id: batchID) else { throw SafetyLayerError.batchNotFound(batchID) }
        let folder = quarantineRoot.appending(path: batchID.uuidString, directoryHint: .isDirectory)
        // Difesa in profondità: si elimina solo una cartella <UUID> direttamente dentro la quarantena.
        guard SafetyGuard.canonicalPath(folder.deletingLastPathComponent()) == SafetyGuard.canonicalPath(quarantineRoot),
              UUID(uuidString: folder.lastPathComponent) == batchID
        else { throw PrivilegedError.invalidPath(folder.path(percentEncoded: false)) }
        if FileSystem.itemExists(at: folder) {
            try await privileged.run([.removeTree(folder)], prompt: "Orderly deve eliminare definitivamente \(batch.quarantinedCount) elementi dalla quarantena.")
            guard !FileSystem.itemExists(at: folder) else {
                throw PrivilegedError.failed("La cartella di quarantena esiste ancora.")
            }
        }
        try await audit.markQuarantinePurged(batchID: batchID)
        Log.safety.info("Quarantena del batch \(batchID.uuidString, privacy: .public) svuotata")
        return batch.quarantinedBytes
    }

    // MARK: - Annullamento

    /// Dopo aver riportato indietro un file spostato, toglie le cartelle rimaste vuote
    /// che il batch stesso aveva creato (es. ~/Documents/Fatture/2026). Mai cartelle preesistenti o protette.
    private func removeEmptyFolders(from folder: URL, createdSince date: Date) {
        var current = folder
        let fm = FileManager.default
        for _ in 0..<6 {
            guard (try? safetyGuard.validate(current)) != nil,
                  let created = try? current.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created >= date.addingTimeInterval(-2),
                  let children = try? fm.contentsOfDirectory(atPath: current.path(percentEncoded: false)),
                  children.allSatisfy({ $0 == ".DS_Store" })
            else { return }
            guard (try? fm.removeItem(at: current)) != nil else { return }
            current = current.deletingLastPathComponent()
        }
    }

    /// Riporta indietro tutto ciò che si può: spostamenti, rinomine, elementi nel Cestino o in quarantena.
    /// Con `only` ripristina solo quelle voci del batch (es. un singolo file).
    public func undo(batchID: UUID, only entryIDs: Set<Int64>? = nil) async throws -> UndoResult {
        guard let batch = try await audit.batch(id: batchID) else { throw SafetyLayerError.batchNotFound(batchID) }
        let entries = try await audit.entries(batchID: batchID)
            .filter { $0.outcome == .succeeded && !$0.restored }
            .filter { entryIDs?.contains($0.id) ?? true }
        var failures: [String] = []
        for entry in entries where entry.purged {
            failures.append("\(URL(filePath: entry.source).lastPathComponent): eliminato definitivamente dalla quarantena.")
        }
        let restorable = entries.filter { !$0.purged }
            .reversed()

        var restored = 0
        var adminRestores: [(AuditEntry, URL, URL)] = []

        for entry in restorable {
            let original = URL(filePath: entry.source)
            guard entry.operation != .deletePermanently else {
                failures.append("\(original.lastPathComponent): eliminato definitivamente, non ripristinabile.")
                continue
            }
            guard let current = entry.destination.map({ URL(filePath: $0) }) else {
                failures.append("\(original.lastPathComponent): posizione attuale sconosciuta.")
                continue
            }
            guard FileSystem.itemExists(at: current) else {
                let reason = entry.operation == .trash ? "non è più nel Cestino" : "non si trova più in \(current.path(percentEncoded: false))"
                failures.append("\(original.lastPathComponent): \(reason).")
                continue
            }
            let target = FileSystem.availableURL(for: original)
            do {
                try safetyGuard.validate(target)
            } catch {
                failures.append("\(original.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            if entry.requiresAdmin {
                adminRestores.append((entry, current, target))
                continue
            }
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: current, to: target)
                try await audit.markRestored(entryID: entry.id, restoredTo: target)
                restored += 1
                if entry.operation == .move || entry.operation == .rename {
                    removeEmptyFolders(from: current.deletingLastPathComponent(), createdSince: batch.createdAt)
                }
            } catch {
                failures.append("\(original.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if !adminRestores.isEmpty {
            var commands: [PrivilegedCommand] = []
            for (_, current, target) in adminRestores {
                commands.append(.makeDirectory(target.deletingLastPathComponent()))
                commands.append(.move(from: current, to: target))
            }
            do {
                try await privileged.run(commands, prompt: "Orderly deve ripristinare \(adminRestores.count) elementi di sistema.")
                for (entry, _, target) in adminRestores {
                    if FileSystem.itemExists(at: target) {
                        try await audit.markRestored(entryID: entry.id, restoredTo: target)
                        restored += 1
                    } else {
                        failures.append("\(target.lastPathComponent): ripristino non riuscito.")
                    }
                }
            } catch {
                failures.append(contentsOf: adminRestores.map { "\($0.2.lastPathComponent): \(error.localizedDescription)" })
            }
        }

        let stillRestorable = try await audit.batch(id: batchID)?.restorableCount ?? 0
        let status: BatchStatus
        if failures.isEmpty && stillRestorable == 0 {
            status = .undone
        } else if restored > 0 || batch.status == .partiallyUndone {
            status = .partiallyUndone
        } else {
            status = batch.status
        }
        try await audit.setStatus(status, for: batchID)
        Log.safety.notice("Annullamento batch \(batchID.uuidString, privacy: .public): \(restored) ripristinati, \(failures.count) problemi")
        return UndoResult(batchID: batchID, restored: restored, failures: failures, status: status)
    }
}
