import CoreEngine
import Foundation
import Observation

@MainActor
@Observable
final class UninstallerModel {
    enum Tab: String, CaseIterable, Identifiable {
        case apps = "App installate"
        case orphans = "Residui orfani"
        var id: String { rawValue }
    }

    var tab: Tab = .apps
    var apps: [InstalledApp] = []
    var isScanningApps = false
    var searchText = ""
    var selectedAppID: URL?

    var leftovers: [Leftover] = []
    var isScanningLeftovers = false
    var selectedLeftovers: Set<URL> = []
    var isRunning = false

    var orphans: [OrphanGroup] = []
    var isScanningOrphans = false
    var selectedOrphans: Set<String> = []

    var pendingPlan: ExecutionPlan?
    var planError: String?

    private var leftoversTask: Task<Void, Never>?
    private let planner = UninstallPlanner()

    var filteredApps: [InstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return apps }
        return apps.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.bundleIdentifier.localizedCaseInsensitiveContains(query) }
    }

    var selectedApp: InstalledApp? { apps.first { $0.id == selectedAppID } }

    var selectedBytes: Int64 {
        (selectedApp?.sizeInBytes ?? 0) + leftovers.filter { selectedLeftovers.contains($0.id) }.reduce(0) { $0 + $1.sizeInBytes }
    }

    var selectionNeedsPassword: Bool {
        if let app = selectedApp, UninstallPlanner.needsAdminToMove(app.url) { return true }
        return leftovers.contains { selectedLeftovers.contains($0.id) && $0.requiresAdmin }
    }

    var selectedOrphanBytes: Int64 {
        orphans.filter { selectedOrphans.contains($0.id) }.reduce(0) { $0 + $1.sizeInBytes }
    }

    // MARK: - Scansioni

    func scanApps() async {
        guard !isScanningApps else { return }
        isScanningApps = true
        apps = await AppScanner().scan()
        isScanningApps = false
        if selectedAppID == nil || selectedApp == nil { select(apps.first) }
    }

    func select(_ app: InstalledApp?) {
        selectedAppID = app?.id
        leftovers = []
        selectedLeftovers = []
        leftoversTask?.cancel()
        guard let app else { return }
        isRunning = RunningApps.isRunning(bundleIdentifier: app.bundleIdentifier)
        isScanningLeftovers = true
        let installed = apps
        leftoversTask = Task {
            let found = await LeftoverFinder().leftovers(for: app, installed: installed)
            guard !Task.isCancelled, self.selectedAppID == app.id else { return }
            self.leftovers = found
            self.selectedLeftovers = Set(found.map(\.id))
            self.isScanningLeftovers = false
        }
    }

    /// Da una notifica: mostra i file rimasti di un'app già cestinata.
    func showTrashedApp(at url: URL) {
        guard let app = PlistParser.app(at: url) else { return }
        tab = .apps
        if !apps.contains(where: { $0.id == app.id }) { apps.insert(app, at: 0) }
        searchText = ""
        select(app)
    }

    /// L'app è già nel Cestino: si tolgono solo i file collegati.
    func isInTrash(_ app: InstalledApp) -> Bool {
        let trash = SafetyGuard.canonicalPath(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash"))
        return SafetyGuard.path(SafetyGuard.canonicalPath(app.url), isInside: trash)
    }

    func scanOrphans() async {
        guard !isScanningOrphans else { return }
        isScanningOrphans = true
        if apps.isEmpty { apps = await AppScanner().scan() }
        let installed = apps
        orphans = await Task.detached { OrphanScanner().scan(installed: installed) }.value
        selectedOrphans = [] // mai preselezionati
        isScanningOrphans = false
    }

    // MARK: - Piani

    func prepareUninstall() {
        guard let app = selectedApp else { return }
        do {
            pendingPlan = try planner.plan(for: app, leftovers: leftovers.filter { selectedLeftovers.contains($0.id) },
                                           includeApp: !isInTrash(app))
        } catch {
            planError = error.localizedDescription
        }
    }

    func prepareOrphanRemoval() {
        let groups = orphans.filter { selectedOrphans.contains($0.id) }
        guard !groups.isEmpty else { return }
        pendingPlan = planner.plan(forOrphans: groups)
    }

    /// Il piano arriva dallo sheet: quando lo sheet si chiude `pendingPlan` torna nil,
    /// quindi non va riletto da lì (era il motivo per cui la conferma non faceva nulla).
    func confirm(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingPlan = nil
        if plan.module == .uninstaller, let app = selectedApp, !isInTrash(app), RunningApps.isRunning(bundleIdentifier: app.bundleIdentifier) {
            guard await RunningApps.quit(bundleIdentifier: app.bundleIdentifier) else {
                appModel.lastError = "\(app.title) non si è chiusa: chiudila e riprova."
                return
            }
        }
        await appModel.execute(plan)
        if plan.module == .uninstaller {
            selectedAppID = nil
            await scanApps()
        } else {
            await scanOrphans()
        }
    }
}
