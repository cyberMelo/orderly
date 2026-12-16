import Foundation
import Testing
@testable import CoreEngine

@Suite("AuditLogger")
struct AuditLoggerTests {
    @Test("Registra batch e voci e li rilegge")
    func roundTrip() async throws {
        let sandbox = try Sandbox()
        let audit = try AuditLogger(databaseURL: sandbox.root.appending(path: "db/history.sqlite"))
        let plan = ExecutionPlan(module: .cleaner, title: "Pulizia", detail: "2 voci", items: [])
        try await audit.beginBatch(for: plan)
        try await audit.record(batchID: plan.id, operation: .trash, source: URL(filePath: "/a"),
                               destination: URL(filePath: "/t/a"), bytes: 100, requiresAdmin: false, outcome: .succeeded)
        let failed = try await audit.record(batchID: plan.id, operation: .trash, source: URL(filePath: "/b"),
                                            destination: nil, bytes: 50, requiresAdmin: false, outcome: .failed, error: "x")
        try await audit.setStatus(.partial, for: plan.id)
        try await audit.markRestored(entryID: failed, restoredTo: URL(filePath: "/tmp/a"))

        let batches = try await audit.batches()
        #expect(batches.count == 1)
        #expect(batches[0].status == .partial)
        #expect(batches[0].itemCount == 2)
        #expect(batches[0].totalBytes == 100)
        #expect(batches[0].module == .cleaner)

        let entries = try await audit.entries(batchID: plan.id)
        #expect(entries.map(\.source) == ["/a", "/b"])
        #expect(entries[0].destination == "/t/a")
        #expect(entries[1].errorMessage == "x")
        #expect(entries[1].restored)
    }

    @Test("La cronologia sopravvive alla riapertura")
    func persists() async throws {
        let sandbox = try Sandbox()
        let url = sandbox.root.appending(path: "db/history.sqlite")
        let plan = ExecutionPlan(module: .organizer, title: "Ordina", items: [])
        do {
            let audit = try AuditLogger(databaseURL: url)
            try await audit.beginBatch(for: plan)
        }
        let reopened = try AuditLogger(databaseURL: url)
        #expect(try await reopened.batch(id: plan.id)?.title == "Ordina")
    }
}
