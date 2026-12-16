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
    /// Resoconto degli elementi non spostati, mostrato in un avviso (non sparisce da solo).
    var failureReport: FailureReport?

    /// Stato dei moduli: creato una volta, sopravvive ai cambi di sezione.
    let organizer = OrganizerModel()
    let cleaner = CleanerModel()
    let uninstaller = UninstallerModel()

    struct FailureReport: Identifiable {
        let id = UUID()
        let message: String
        /// Almeno un'app non è stata rimossa per mancanza del permesso "Gestione app".
        let needsAppManagement: Bool
    }

    /// Impostazioni di Sistema › Privacy e sicurezza › Gestione app.
    static let appManagementSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!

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

    func openAppManagementSettings() {
        NSWorkspace.shared.open(Self.appManagementSettingsURL)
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
                if plan.module == .organizer {
                    toast = "Fatto: \(result.succeeded) file sistemati"
                } else {
                    toast = plan.requiresAdmin
                        ? "Fatto: \(result.succeeded) elementi tolti (\(freed)), quelli di sistema sono in quarantena"
                        : "Fatto: \(result.succeeded) elementi nel Cestino (\(freed))"
                }
            } else {
                toast = nil
                let lines = result.failures.prefix(6).map { "• \($0.source.lastPathComponent): \($0.message)" }
                var message = "\(result.succeeded) elementi spostati, \(result.failures.count + result.skipped) no."
                if result.skipped > 0 { message += "\n• \(result.skipped) annullati (password non inserita)." }
                if !lines.isEmpty { message += "\n" + lines.joined(separator: "\n") }
                let appBlocked = result.failures.contains { $0.source.pathExtension.lowercased() == "app" }
                if appBlocked {
                    message += "\n\nmacOS blocca la rimozione delle app finché Orderly non ha il permesso \"Gestione app\". Attivalo in Impostazioni di Sistema e riprova."
                }
                failureReport = FailureReport(message: message, needsAppManagement: appBlocked)
            }
            await loadHistory()
            return result
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Elimina snapshot locali di Time Machine (definitivo, con password).
    func deleteSnapshots(_ snapshots: [LocalSnapshot]) async {
        guard let safetyLayer else { return }
        do {
            let result = try await safetyLayer.deleteSnapshots(snapshots)
            if result.failures.isEmpty {
                toast = "Eliminati \(result.succeeded) snapshot"
            } else {
                failureReport = FailureReport(
                    message: "\(result.succeeded) snapshot eliminati, \(result.failures.count) no.\n" + (result.failures.first?.message ?? ""),
                    needsAppManagement: false
                )
            }
        } catch {
            lastError = error.localizedDescription
        }
        await loadHistory()
    }

    /// Elimina definitivamente gli elementi che un batch ha messo in quarantena.
    func purgeQuarantine(_ batch: AuditBatch) async {
        guard let safetyLayer else { return }
        do {
            let freed = try await safetyLayer.purgeQuarantine(batchID: batch.id)
            toast = "Quarantena svuotata: liberati \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))"
        } catch PrivilegedError.cancelledByUser {
            toast = nil
        } catch {
            lastError = error.localizedDescription
        }
        await loadHistory()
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
