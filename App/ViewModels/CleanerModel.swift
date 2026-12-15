import AppKit
import CoreEngine
import Foundation
import Observation

@MainActor
@Observable
final class CleanerModel {
    var results: [CleanerResult] = []
    var isScanning = false
    var selected: Set<String> = []
    var expanded: Set<String> = []
    /// Elementi esclusi a mano dentro una voce selezionata.
    var excludedItems: Set<URL> = []
    var pendingPlan: ExecutionPlan?

    var snapshots: [LocalSnapshot] = []
    var selectedSnapshots: Set<String> = []
    var confirmSnapshots = false

    private var scanTask: Task<Void, Never>?

    var selectedBytes: Int64 {
        results.filter { selected.contains($0.id) }
            .flatMap(\.items)
            .filter { !excludedItems.contains($0.url) }
            .reduce(0) { $0 + $1.sizeInBytes }
    }

    func results(in category: CleanerCategory) -> [CleanerResult] {
        results.filter { $0.target.category == category }
    }

    func scan() {
        scanTask?.cancel()
        isScanning = true
        scanTask = Task {
            let settings = CleanerSettings.load()
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let found = await CleanerScanner(settings: settings, runningBundleIDs: running)
                .scan(CleanerTarget.defaults(settings: settings))
            let snaps = await Task.detached { (try? APFSSnapshotManager.list()) ?? [] }.value
            guard !Task.isCancelled else { return }
            results = found
            snapshots = snaps
            selected = CleanerPlanner.recommended(found)
            excludedItems = []
            selectedSnapshots = []
            isScanning = false
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        isScanning = false
    }

    func selectRecommended() {
        selected = CleanerPlanner.recommended(results)
        excludedItems = []
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func prepare() {
        let chosen = results.filter { selected.contains($0.id) }
        let plan = CleanerPlanner.plan(chosen, excludingItems: excludedItems)
        guard !plan.items.isEmpty else { return }
        pendingPlan = plan
    }

    func confirm(_ plan: ExecutionPlan, using appModel: AppModel) async {
        pendingPlan = nil
        await appModel.execute(plan)
        scan()
    }

    func deleteSelectedSnapshots(using appModel: AppModel) async {
        let chosen = snapshots.filter { selectedSnapshots.contains($0.id) }
        guard !chosen.isEmpty else { return }
        await appModel.deleteSnapshots(chosen)
        snapshots = await Task.detached { (try? APFSSnapshotManager.list()) ?? [] }.value
        selectedSnapshots = []
    }
}
