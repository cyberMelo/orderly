import Foundation
import Testing
@testable import CoreEngine

@Suite("SafetyLayer: esecuzione e annullamento")
struct SafetyLayerTests {
    @Test("Sposta, rinomina e cestina, poi ripristina tutto")
    func executeAndUndo() async throws {
        let sandbox = try Sandbox()
        let (layer, audit) = try sandbox.makeLayer()
        let invoice = try sandbox.file("Downloads/fattura.pdf", contents: "fattura")
        let photo = try sandbox.file("Downloads/IMG_1.jpg", contents: "foto")
        let installer = try sandbox.file("Downloads/setup.dmg", contents: "dmg")
        let invoiceTarget = sandbox.home.appending(path: "Documents/Fatture/2026/fattura.pdf")

        let plan = ExecutionPlan(module: .organizer, title: "Prova", items: [
            ExecutionItem(source: invoice, action: .move(to: invoiceTarget), reason: "Fattura"),
            ExecutionItem(source: photo, action: .rename(to: "2026-12-15_IMG_1.jpg"), reason: "Rinomina"),
            ExecutionItem(source: installer, action: .trash, reason: "Vecchio installer"),
        ])
        let result = try await layer.execute(plan)
        #expect(result.status == .completed)
        #expect(result.succeeded == 3)
        #expect(!FileSystem.itemExists(at: invoice))
        #expect(try sandbox.read(invoiceTarget) == "fattura")
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Downloads/2026-12-15_IMG_1.jpg")))
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: ".Trash/setup.dmg")))

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 3)
        #expect(undo.failures.isEmpty)
        #expect(undo.status == .undone)
        #expect(try sandbox.read(invoice) == "fattura")
        #expect(try sandbox.read(photo) == "foto")
        #expect(try sandbox.read(installer) == "dmg")
        #expect(try await audit.batch(id: plan.id)?.status == .undone)
    }

    @Test("Non sovrascrive mai: usa nome (1)")
    func neverOverwrites() async throws {
        let sandbox = try Sandbox()
        let (layer, _) = try sandbox.makeLayer()
        let source = try sandbox.file("Downloads/doc.pdf", contents: "nuovo")
        let existing = try sandbox.file("Documents/doc.pdf", contents: "vecchio")

        let plan = ExecutionPlan(module: .organizer, title: "Collisione", items: [
            ExecutionItem(source: source, action: .move(to: existing), reason: "test"),
        ])
        _ = try await layer.execute(plan)
        #expect(try sandbox.read(existing) == "vecchio")
        #expect(try sandbox.read(sandbox.home.appending(path: "Documents/doc (1).pdf")) == "nuovo")
    }

    @Test("Annullando, se l'originale è di nuovo occupato non lo sovrascrive")
    func undoAvoidsConflicts() async throws {
        let sandbox = try Sandbox()
        let (layer, _) = try sandbox.makeLayer()
        let source = try sandbox.file("Downloads/a.txt", contents: "originale")
        let plan = ExecutionPlan(module: .organizer, title: "Conflitto", items: [
            ExecutionItem(source: source, action: .move(to: sandbox.home.appending(path: "Documents/a.txt")), reason: "test"),
        ])
        _ = try await layer.execute(plan)
        try sandbox.file("Downloads/a.txt", contents: "nuovo arrivato")

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 1)
        #expect(try sandbox.read(source) == "nuovo arrivato")
        #expect(try sandbox.read(sandbox.home.appending(path: "Downloads/a (1).txt")) == "originale")
    }

    @Test("I percorsi protetti vengono rifiutati e registrati come errore")
    func refusesProtectedPaths() async throws {
        let sandbox = try Sandbox()
        let (layer, audit) = try sandbox.makeLayer()
        let ok = try sandbox.file("Downloads/ok.txt")
        let plan = ExecutionPlan(module: .cleaner, title: "Misto", items: [
            ExecutionItem(source: sandbox.home.appending(path: "Downloads"), action: .trash, reason: "no"),
            ExecutionItem(source: URL(filePath: "/System/Library"), action: .trash, reason: "no"),
            ExecutionItem(source: ok, action: .trash, reason: "sì"),
        ])
        let result = try await layer.execute(plan)
        #expect(result.status == .partial)
        #expect(result.succeeded == 1)
        #expect(result.failures.count == 2)
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Downloads")))
        let outcomes = try await audit.entries(batchID: plan.id).map(\.outcome)
        #expect(outcomes == [.failed, .failed, .succeeded])
    }

    @Test("Non segnala come ripristinabile un file già svuotato dal Cestino")
    func reportsEmptiedTrash() async throws {
        let sandbox = try Sandbox()
        let (layer, _) = try sandbox.makeLayer()
        let file = try sandbox.file("Downloads/vecchio.pkg")
        let plan = ExecutionPlan(module: .cleaner, title: "Cestino", items: [
            ExecutionItem(source: file, action: .trash, reason: "test"),
        ])
        _ = try await layer.execute(plan)
        try FileManager.default.removeItem(at: sandbox.home.appending(path: ".Trash/vecchio.pkg"))

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 0)
        #expect(undo.failures.count == 1)
        #expect(undo.failures[0].contains("Cestino"))
    }

    @Test("Le voci con password vanno in quarantena e si ripristinano")
    func quarantineRoundTrip() async throws {
        let sandbox = try Sandbox()
        let (layer, audit) = try sandbox.makeLayer()
        // Simula un residuo "di sistema" (in realtà nella sandbox: il finto root non chiede password).
        let leftover = try sandbox.file("SystemLike/Application Support/com.example.helper/data.bin", contents: "residuo")
        let folder = leftover.deletingLastPathComponent()

        let plan = ExecutionPlan(module: .uninstaller, title: "Disinstalla Example", items: [
            ExecutionItem(source: folder, action: .trash, reason: "Residuo", requiresAdmin: true),
        ])
        let result = try await layer.execute(plan)
        #expect(result.status == .completed)
        #expect(!FileSystem.itemExists(at: folder))
        let entry = try #require(try await audit.entries(batchID: plan.id).first)
        #expect(entry.operation == .quarantine)
        #expect(entry.destination?.contains(plan.id.uuidString) == true)

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 1)
        #expect(try sandbox.read(leftover) == "residuo")
    }

    @Test("Se l'utente annulla la password, le voci restano dove sono")
    func passwordCancelled() async throws {
        let sandbox = try Sandbox()
        let (layer, _) = try sandbox.makeLayer(privileged: FakePrivileged(shouldCancel: true))
        let leftover = try sandbox.file("SystemLike/LaunchDaemons/com.example.plist")
        let plan = ExecutionPlan(module: .uninstaller, title: "Annullato", items: [
            ExecutionItem(source: leftover, action: .trash, reason: "Residuo", requiresAdmin: true),
        ])
        let result = try await layer.execute(plan)
        #expect(result.status == .failed)
        #expect(result.skipped == 1)
        #expect(FileSystem.itemExists(at: leftover))
    }

    @Test("Se il comando con password si ferma a metà, ciò che è già spostato resta ripristinabile")
    func partialPrivilegedFailure() async throws {
        let sandbox = try Sandbox()
        // mkdir + primo spostamento, poi errore sul secondo.
        let (layer, audit) = try sandbox.makeLayer(privileged: FakePrivileged(failAfter: 2))
        let first = try sandbox.file("SystemLike/LaunchDaemons/com.example.a.plist", contents: "a")
        let second = try sandbox.file("SystemLike/LaunchDaemons/com.example.b.plist", contents: "b")
        let plan = ExecutionPlan(module: .uninstaller, title: "Parziale", items: [
            ExecutionItem(source: first, action: .trash, reason: "Residuo", requiresAdmin: true),
            ExecutionItem(source: second, action: .trash, reason: "Residuo", requiresAdmin: true),
        ])
        let result = try await layer.execute(plan)
        #expect(result.status == .partial)
        #expect(result.succeeded == 1)
        #expect(FileSystem.itemExists(at: second))
        let outcomes = try await audit.entries(batchID: plan.id).map(\.outcome)
        #expect(outcomes.sorted { $0.rawValue < $1.rawValue } == [.failed, .succeeded])

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 1)
        #expect(try sandbox.read(first) == "a")
    }

    @Test("Svuotare la quarantena elimina solo quella cartella e rende gli elementi non ripristinabili")
    func purgeQuarantine() async throws {
        let sandbox = try Sandbox()
        let (layer, audit) = try sandbox.makeLayer()
        let leftover = try sandbox.file("SystemLike/LaunchDaemons/com.example.plist", contents: "x")
        let keep = try sandbox.file("Downloads/tieni.txt")
        let plan = ExecutionPlan(module: .uninstaller, title: "Quarantena", items: [
            ExecutionItem(source: leftover, action: .trash, sizeInBytes: 10, reason: "Residuo", requiresAdmin: true),
        ])
        _ = try await layer.execute(plan)
        #expect(try await audit.batch(id: plan.id)?.quarantinedCount == 1)
        #expect(try await audit.batch(id: plan.id)?.quarantinedBytes == 10)

        let freed = try await layer.purgeQuarantine(batchID: plan.id)
        #expect(freed == 10)
        #expect(!FileSystem.itemExists(at: sandbox.root.appending(path: "quarantine/\(plan.id.uuidString)")))
        #expect(FileSystem.itemExists(at: sandbox.root.appending(path: "quarantine")))
        #expect(FileSystem.itemExists(at: keep))
        #expect(try await audit.batch(id: plan.id)?.quarantinedCount == 0)

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 0)
        #expect(undo.failures.first?.contains("quarantena") == true)
        #expect(!FileSystem.itemExists(at: leftover))
    }

    @Test("Una rinomina con / viene rifiutata")
    func rejectsBadNames() async throws {
        let sandbox = try Sandbox()
        let (layer, _) = try sandbox.makeLayer()
        let file = try sandbox.file("Downloads/x.txt")
        let plan = ExecutionPlan(module: .organizer, title: "Nome", items: [
            ExecutionItem(source: file, action: .rename(to: "../../evil.txt"), reason: "test"),
        ])
        let result = try await layer.execute(plan)
        #expect(result.failures.count == 1)
        #expect(FileSystem.itemExists(at: file))
    }

    @Test("Ripristino di un solo file e pulizia delle cartelle create dal batch")
    func undoSingleEntry() async throws {
        let sandbox = try Sandbox()
        let (layer, audit) = try sandbox.makeLayer()
        let a = try sandbox.file("Downloads/a.pdf", contents: "a")
        let b = try sandbox.file("Downloads/b.pdf", contents: "b")
        let plan = ExecutionPlan(module: .organizer, title: "Due file", items: [
            ExecutionItem(source: a, action: .move(to: sandbox.home.appending(path: "Documents/Nuova/2026/a.pdf")), reason: "test"),
            ExecutionItem(source: b, action: .move(to: sandbox.home.appending(path: "Documents/Altra/b.pdf")), reason: "test"),
        ])
        _ = try await layer.execute(plan)
        #expect(try await audit.batch(id: plan.id)?.restorableCount == 2)

        let entryA = try #require(try await audit.entries(batchID: plan.id).first { $0.source.hasSuffix("/a.pdf") })
        let first = try await layer.undo(batchID: plan.id, only: [entryA.id])
        #expect(first.restored == 1)
        #expect(first.status == .partiallyUndone)
        #expect(try sandbox.read(a) == "a")
        // Le cartelle create per a.pdf e rimaste vuote non ci sono più; Documents sì.
        #expect(!FileSystem.itemExists(at: sandbox.home.appending(path: "Documents/Nuova")))
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Documents")))
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Documents/Altra/b.pdf")))
        #expect(try await audit.batch(id: plan.id)?.restorableCount == 1)

        let rest = try await layer.undo(batchID: plan.id)
        #expect(rest.status == .undone)
        #expect(try await audit.batch(id: plan.id)?.isRestorable == false)
    }
}
