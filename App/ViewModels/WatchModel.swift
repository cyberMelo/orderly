import AppKit
import CoreEngine
import Foundation
import Observation
import ServiceManagement

/// Monitoraggio in background: Download (ordine automatico) e Cestino (app cestinate).
/// Le preferenze restano in UserDefaults.
@MainActor
@Observable
final class WatchModel {
    private static let downloadsKey = "watchDownloads"
    private static let trashKey = "watchTrash"

    var watchDownloads = UserDefaults.standard.bool(forKey: WatchModel.downloadsKey) {
        didSet {
            UserDefaults.standard.set(watchDownloads, forKey: Self.downloadsKey)
            applySettings()
        }
    }

    var watchTrash = UserDefaults.standard.bool(forKey: WatchModel.trashKey) {
        didSet {
            UserDefaults.standard.set(watchTrash, forKey: Self.trashKey)
            applySettings()
        }
    }

    /// Apri Orderly all'accesso: il monitoraggio funziona solo con l'app aperta.
    var openAtLogin: Bool {
        get {
            _ = loginItemRevision
            return SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                appModel?.lastError = "Non riesco a cambiare l'apertura all'accesso: \(error.localizedDescription)"
            }
            loginItemRevision += 1
        }
    }
    /// Forza l'aggiornamento della UI dopo un cambio di `openAtLogin`.
    private var loginItemRevision = 0

    var isActive: Bool { downloadsWatcher?.isRunning == true || trashWatcher?.isRunning == true }
    var problem: String?
    /// Monitoraggio acceso ma notifiche negate: gli spostamenti avvengono senza avviso.
    private(set) var notificationsDenied = false

    private weak var appModel: AppModel?
    private var downloadsWatcher: FolderWatcher?
    private var trashWatcher: FolderWatcher?
    /// App già segnalate, per non ripetere la notifica.
    private var notifiedApps = Set<URL>()
    private var trashCheckedSince = Date.now
    private var organizing = false
    private var downloadsSince = Date.now

    private let home = FileManager.default.homeDirectoryForCurrentUser

    func start(with appModel: AppModel) {
        self.appModel = appModel
        applySettings()
    }

    private func applySettings() {
        guard appModel != nil else { return }
        problem = nil

        if watchDownloads, downloadsWatcher == nil {
            let watcher = FolderWatcher(url: home.appending(path: "Downloads", directoryHint: .isDirectory), debounce: 4) { [weak self] in
                Task { @MainActor in await self?.downloadsChanged() }
            }
            if watcher.start() {
                downloadsWatcher = watcher
                // Solo i file che arrivano da adesso: quelli già presenti si ordinano a mano, con l'anteprima.
                downloadsSince = .now
                Task { await requestNotifications() }
            } else {
                problem = "Non riesco a osservare Download: controlla l'Accesso completo al disco."
            }
        } else if !watchDownloads {
            downloadsWatcher?.stop()
            downloadsWatcher = nil
        }

        if watchTrash, trashWatcher == nil {
            trashCheckedSince = .now
            let watcher = FolderWatcher(url: home.appending(path: ".Trash", directoryHint: .isDirectory), debounce: 3) { [weak self] in
                Task { @MainActor in await self?.trashChanged() }
            }
            if watcher.start() {
                trashWatcher = watcher
                Task { await requestNotifications() }
            } else {
                problem = "Non riesco a osservare il Cestino: serve l'Accesso completo al disco."
            }
        } else if !watchTrash {
            trashWatcher?.stop()
            trashWatcher = nil
        }
        Task { await refreshNotificationStatus() }
    }

    private func requestNotifications() async {
        if !(await NotificationManager.shared.requestAuthorization()) {
            problem = "Le notifiche di Orderly sono disattivate in Impostazioni di Sistema › Notifiche."
        }
        await refreshNotificationStatus()
    }

    /// Da richiamare quando Orderly torna in primo piano: l'utente può averle attivate nel frattempo.
    func refreshNotificationStatus() async {
        guard isActive else { notificationsDenied = false; return }
        notificationsDenied = await NotificationManager.shared.isDenied()
        if !notificationsDenied, problem?.contains("notifiche") == true { problem = nil }
    }

    func openNotificationSettings() {
        NSWorkspace.shared.open(NotificationManager.settingsURL)
    }

    // MARK: - Download

    private func downloadsChanged() async {
        guard let appModel, watchDownloads, !organizing else { return }
        organizing = true
        defer { organizing = false }
        let rules = AutoOrganizer.automaticRules(appModel.organizer.ruleSet)
        guard !rules.rules.isEmpty, appModel.organizer.rulesLoaded else { return }
        let preview = await Task.detached { await OrganizerScanner().preview(rules) }.value
        // File ancora in scrittura: si ricontrolla tra poco, solo se ce ne sono.
        if preview.waitingFiles > 0 { downloadsWatcher?.recheck(after: 20) }
        // Mai toccare i file ripristinati dalla Cronologia o tolti a mano dall'Anteprima.
        var excluded = await appModel.restoredSources()
        let organizer = appModel.organizer
        for proposal in organizer.preview.proposals
        where !organizer.selected.contains(proposal.id) && organizer.alternatives(to: proposal).allSatisfy({ !organizer.selected.contains($0.id) }) {
            excluded.insert(SafetyGuard.canonicalPath(proposal.file.url))
        }
        let plan = AutoOrganizer.plan(preview, rules: rules, onlyAddedAfter: downloadsSince, excluding: excluded)
        // Senza nomi di file: solo i conteggi, per capire perché un file non è stato spostato.
        Log.watcher.notice("Controllo Download: \(preview.proposals.count) proposte, \(preview.waitingFiles) in scrittura, \(excluded.count) esclusi, \(plan?.items.count ?? 0) da spostare")
        guard let plan else { return }
        guard let result = await appModel.execute(plan, quiet: true), result.succeeded > 0 else { return }
        let count = result.succeeded
        NotificationManager.shared.post(
            title: count == 1 ? "1 file sistemato in Download" : "\(count) file sistemati in Download",
            body: "Orderly ha applicato le tue regole. Puoi annullare dalla Cronologia.",
            info: ["section": SidebarSection.history.rawValue]
        )
        appModel.organizer.scan()
    }

    // MARK: - Cestino

    private func trashChanged() async {
        guard let appModel, watchTrash else { return }
        let since = trashCheckedSince
        let trashed = await Task.detached { TrashedAppDetector().apps(addedSince: since) }.value
            .filter { !notifiedApps.contains($0.url) }
        guard !trashed.isEmpty else { return }
        if appModel.uninstaller.apps.isEmpty { await appModel.uninstaller.scanApps() }
        let installed = appModel.uninstaller.apps
        for app in trashed {
            notifiedApps.insert(app.url)
            let leftovers = await LeftoverFinder().leftovers(for: app, installed: installed)
            guard !leftovers.isEmpty else { continue }
            let bytes = leftovers.reduce(0) { $0 + $1.sizeInBytes }
            NotificationManager.shared.post(
                title: "Hai cestinato \(app.title)",
                body: "Restano \(leftovers.count) file collegati (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))). Clicca per vederli.",
                info: ["section": SidebarSection.uninstaller.rawValue, "trashedApp": app.url.path(percentEncoded: false)]
            )
        }
    }
}
