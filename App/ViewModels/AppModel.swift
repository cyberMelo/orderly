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
    /// Spazio tolto nella settimana corrente (Cestino, quarantena, eliminazioni non ripristinate).
    /// Finché il Cestino non viene svuotato, parte di questo spazio è ancora occupato.
    var freedThisWeek: Int64 = 0
    var lastError: String?
    var toast: String?
    /// Resoconto degli elementi non spostati, mostrato in un avviso (non sparisce da solo).
    var failureReport: FailureReport?

    /// Stato dei moduli: creato una volta, sopravvive ai cambi di sezione.
    let organizer = OrganizerModel()
    let cleaner = CleanerModel()
    let uninstaller = UninstallerModel()
    let watch = WatchModel()
    let startup = StartupModel()
    let paperless = PaperlessModel()

    /// Apre la finestra principale anche se è stata chiusa (impostata dalla barra dei menu).
    var openMainWindow: (() -> Void)?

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

    private var started = false

    func start() async {
        guard !started else { return }
        started = true
        refreshFullDiskAccess()
        // Scansioni in sola lettura per Panoramica, badge e Menu Bar.
        NotificationManager.shared.activate()
        NotificationManager.shared.onOpen = { [weak self] info in self?.handleNotification(info) }
        organizer.loadRules()
        organizer.scan()
        cleaner.scan()
        Task { await uninstaller.scanOrphans() }
        Task { await startup.scan() }
        do {
            let audit = try AuditLogger(databaseURL: OrderlyPaths.auditDatabase())
            self.audit = audit
            self.safetyLayer = SafetyLayer(audit: audit)
            await loadHistory()
        } catch {
            lastError = error.localizedDescription
        }
        // Il monitoraggio parte dopo la Cronologia: ogni azione automatica va registrata.
        watch.start(with: self)
    }

    /// Clic su una notifica: apre la sezione giusta (e, per un'app cestinata, i suoi file).
    private func handleNotification(_ info: [String: String]) {
        if let raw = info["section"], let section = SidebarSection(rawValue: raw) {
            selection = section
        }
        if let path = info["trashedApp"] {
            uninstaller.showTrashedApp(at: URL(filePath: path))
        }
        openMainWindow?()
        NSApp.activate()
    }

    // MARK: - Riepiloghi per Panoramica, badge e Menu Bar

    /// File che le regole sistemerebbero (selezione predefinita, un file conta una volta).
    var filesToOrganize: Int {
        organizer.preview.defaultSelection(rules: organizer.ruleSet.rules).count
    }

    /// Spazio delle voci consigliate della Pulizia Disco.
    var recommendedCleanupBytes: Int64 {
        let ids = CleanerPlanner.recommended(cleaner.results)
        return cleaner.results.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.sizeInBytes }
    }

    var orphanCount: Int { uninstaller.orphans.count }

    /// Elementi in quarantena non ancora eliminati.
    var quarantinedItems: Int { history.reduce(0) { $0 + $1.quarantinedCount } }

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
            let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now.addingTimeInterval(-7 * 86_400)
            freedThisWeek = try await audit.bytesFreed(since: weekStart)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Esegue un piano già confermato dall'utente e aggiorna Cronologia e toast.
    /// Con `quiet` (azioni automatiche) niente toast né avvisi: l'esito è nella Cronologia e nella notifica.
    @discardableResult
    func execute(_ plan: ExecutionPlan, quiet: Bool = false) async -> BatchResult? {
        guard let safetyLayer else {
            lastError = "La cronologia non è disponibile: operazione non eseguita."
            return nil
        }
        do {
            let result = try await safetyLayer.execute(plan)
            let freed = ByteCountFormatter.string(fromByteCount: result.bytesProcessed, countStyle: .file)
            if quiet {
                await loadHistory()
                return result
            }
            // Non nelle azioni automatiche: azzererebbe le selezioni che l'utente sta facendo.
            refreshRelated(after: plan.module)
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

    /// Annulla un batch, o solo alcune sue voci (es. un singolo file).
    func undo(_ batch: AuditBatch, only entryIDs: Set<Int64>? = nil) async {
        guard let safetyLayer else { return }
        do {
            let result = try await safetyLayer.undo(batchID: batch.id, only: entryIDs)
            if result.failures.isEmpty {
                toast = result.restored == 1 ? "Ripristinato 1 elemento" : "Ripristinati \(result.restored) elementi"
            } else {
                // Gli errori restano visibili con il motivo, non in un toast che sparisce.
                let lines = result.failures.prefix(8).map { "• \($0)" }
                var message = "\(result.restored) ripristinati, \(result.failures.count) no:\n" + lines.joined(separator: "\n")
                if result.failures.count > 8 { message += "\n…e altri \(result.failures.count - 8)" }
                failureReport = FailureReport(message: message, needsAppManagement: false)
            }
        } catch PrivilegedError.cancelledByUser {
            toast = nil
        } catch {
            lastError = error.localizedDescription
        }
        await loadHistory()
        refreshModules(after: batch.module)
    }

    /// Dopo un ripristino i file sono di nuovo al loro posto: si aggiornano anteprime e badge.
    private func refreshModules(after module: OrderlyModule) {
        switch module {
        case .organizer: organizer.scan()
        case .cleaner: cleaner.scan()
        case .orphans, .uninstaller: Task { await uninstaller.scanOrphans() }
        case .startup: Task { await startup.scan() }
        case .duplicates, .manual: break
        }
    }

    /// Dopo un'operazione gli altri moduli possono mostrare file che non ci sono più
    /// (es. la Pulizia Disco proponeva la cache di un'app appena disinstallata): si riaggiornano.
    private func refreshRelated(after module: OrderlyModule) {
        switch module {
        case .uninstaller, .orphans:
            cleaner.scan()
            Task { await startup.scan() }
        case .organizer, .duplicates:
            cleaner.scan()
        case .cleaner:
            organizer.scan()
            Task { await uninstaller.scanOrphans() }
        case .startup, .manual:
            break
        }
    }

    /// File riportati indietro dalla Cronologia (percorsi canonici): l'automatismo non li tocca.
    func restoredSources() async -> Set<String> {
        guard let audit else { return [] }
        let paths = (try? await audit.restoredSources()) ?? []
        return Set(paths.map { SafetyGuard.canonicalPath(URL(filePath: $0)) })
    }

    /// Le singole voci di un batch, per il dettaglio in Cronologia.
    func entries(of batch: AuditBatch) async -> [AuditEntry] {
        guard let audit else { return [] }
        return (try? await audit.entries(batchID: batch.id)) ?? []
    }
}
