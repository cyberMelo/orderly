import AppKit
import CoreEngine
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    var selection: SidebarSection? = .overview
    var fullDiskAccess: FullDiskAccessStatus = .unknown
    var history: [AuditBatch] = []
    var lastError: String?
    var toast: String?

    private var audit: AuditLogger?
    private var safetyLayer: SafetyLayer?

    func start() async {
        refreshFullDiskAccess()
        do {
            let audit = try AuditLogger(databaseURL: OrderlyPaths.auditDatabase())
            self.audit = audit
            self.safetyLayer = SafetyLayer(audit: audit)
            await loadHistory()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshFullDiskAccess() {
        fullDiskAccess = FullDiskAccessChecker().check()
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccessChecker.settingsURL)
    }

    func loadHistory() async {
        guard let audit else { return }
        do {
            history = try await audit.batches()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Esegue un piano già confermato dall'utente e aggiorna Cronologia e toast.
    @discardableResult
    func execute(_ plan: ExecutionPlan) async -> BatchResult? {
        guard let safetyLayer else {
            lastError = "La cronologia non è disponibile: operazione non eseguita."
            return nil
        }
        do {
            let result = try await safetyLayer.execute(plan)
            let freed = ByteCountFormatter.string(fromByteCount: result.bytesProcessed, countStyle: .file)
            if result.failures.isEmpty && result.skipped == 0 {
                toast = "Fatto: \(result.succeeded) elementi nel Cestino (\(freed))"
            } else {
                toast = "\(result.succeeded) elementi spostati, \(result.failures.count + result.skipped) non spostati"
            }
            await loadHistory()
            return result
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func undo(_ batch: AuditBatch) async {
        guard let safetyLayer else { return }
        do {
            let result = try await safetyLayer.undo(batchID: batch.id)
            if result.failures.isEmpty {
                toast = "Ripristinati \(result.restored) elementi"
            } else {
                toast = "Ripristinati \(result.restored) elementi, \(result.failures.count) non ripristinabili"
            }
        } catch {
            lastError = error.localizedDescription
        }
        await loadHistory()
    }
}
