import Foundation

/// Costruisce i piani di disinstallazione e di rimozione degli orfani.
/// Il piano poi passa da Anteprima → Conferma → SafetyLayer.
public struct UninstallPlanner: Sendable {
    public enum PlanError: Error, LocalizedError, Equatable {
        case protectedApp(String)

        public var errorDescription: String? {
            switch self {
            case .protectedApp(let message): message
            }
        }
    }

    public let safetyGuard: SafetyGuard

    public init(safetyGuard: SafetyGuard = SafetyGuard()) {
        self.safetyGuard = safetyGuard
    }

    /// Piano per l'app e i residui scelti. Il bundle richiede la password se l'utente non può cancellarlo.
    public func plan(for app: InstalledApp, leftovers: [Leftover], includeApp: Bool = true) throws -> ExecutionPlan {
        do {
            try safetyGuard.validateApplication(at: app.url, bundleIdentifier: app.bundleIdentifier)
        } catch {
            throw PlanError.protectedApp(error.localizedDescription)
        }
        var items: [ExecutionItem] = []
        if includeApp {
            let needsAdmin = Self.needsAdminToMove(app.url)
            items.append(ExecutionItem(
                source: app.url, action: .trash, sizeInBytes: app.sizeInBytes, risk: .high,
                reason: "Applicazione", requiresAdmin: needsAdmin
            ))
        }
        items += leftovers.filter { safetyGuard.isAllowed($0.url) }.map(Self.item)
        return ExecutionPlan(
            module: .uninstaller,
            title: "Disinstallata \(app.title)",
            detail: "\(items.count) elementi" + (app.version.map { " · versione \($0)" } ?? ""),
            items: items
        )
    }

    public func plan(forOrphans groups: [OrphanGroup]) -> ExecutionPlan {
        let items = groups.flatMap(\.items).filter { safetyGuard.isAllowed($0.url) }.map(Self.item)
        let title = groups.count == 1 ? "Residui di \(groups[0].bundleIdentifier)" : "Residui di \(groups.count) app rimosse"
        return ExecutionPlan(module: .orphans, title: title, detail: "\(items.count) elementi", items: items)
    }

    /// Spostare una cartella (anche nel Cestino) richiede di poter scrivere sia nella cartella che la contiene
    /// sia nella cartella stessa (per aggiornare ".."). Le app installate con un pacchetto spesso sono di root:
    /// /Applications è scrivibile ma il bundle no, e senza password lo spostamento fallisce.
    public static func needsAdminToMove(_ url: URL) -> Bool {
        let fm = FileManager.default
        let path = url.path(percentEncoded: false)
        let parent = url.deletingLastPathComponent().path(percentEncoded: false)
        if !fm.isWritableFile(atPath: parent) || !fm.isDeletableFile(atPath: path) { return true }
        if FileSystem.isDirectory(url), !fm.isWritableFile(atPath: path) { return true }
        return false
    }

    static func item(_ leftover: Leftover) -> ExecutionItem {
        ExecutionItem(
            source: leftover.url, action: .trash, sizeInBytes: leftover.sizeInBytes,
            risk: leftover.requiresAdmin ? .high : .moderate,
            reason: leftover.reason, requiresAdmin: leftover.requiresAdmin
        )
    }
}
