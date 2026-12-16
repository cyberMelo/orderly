import AppKit
import CoreEngine
import Foundation
import Observation

@MainActor
@Observable
final class StartupModel {
    var items: [StartupItem] = []
    var isScanning = false
    var selected: Set<URL> = []
    var pendingPlan: ExecutionPlan?

    /// Impostazioni di Sistema › Generali › Elementi di login ed estensioni.
    static let loginItemsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    var disableable: [StartupItem] { items.filter { $0.canDisable } }
    var appManaged: [StartupItem] { items.filter { !$0.canDisable } }
    /// Programmi che non esistono più: i candidati più sicuri da togliere.
    var leftovers: [StartupItem] { items.filter { $0.canDisable && $0.isLeftover } }
    var selectedItems: [StartupItem] { items.filter { selected.contains($0.id) } }
    var selectionNeedsPassword: Bool { selectedItems.contains { $0.requiresAdmin } }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        let found = await Task.detached {
            let installed = await AppScanner().scan(includeDetails: false)
            return StartupScanner().scan(installed: installed, runningLabels: StartupScanner.runningLabels())
        }.value
        items = found
        // Le scelte restano tra una scansione e l'altra, ma solo per ciò che c'è ancora. Niente preselezioni.
        selected.formIntersection(Set(found.map(\.id)))
        isScanning = false
    }

    func toggle(_ item: StartupItem, _ on: Bool) {
        if on { selected.insert(item.id) } else { selected.remove(item.id) }
    }

    func prepareDisable() {
        pendingPlan = StartupPlanner.plan(disabling: selectedItems)
    }

    func confirm(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingPlan = nil
        await appModel.execute(plan)
        selected = []
        await scan()
    }

    func reveal(_ item: StartupItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.plistURL])
    }

    func openLoginItemsSettings() {
        NSWorkspace.shared.open(Self.loginItemsSettingsURL)
    }
}
