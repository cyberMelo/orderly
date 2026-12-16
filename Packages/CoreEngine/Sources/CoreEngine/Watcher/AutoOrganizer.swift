import Foundation

/// Cosa può fare da solo il monitoraggio di Download, senza conferma:
/// solo spostare o rinominare con le regole attive e preselezionate. Mai il Cestino.
/// Tutto resta registrato nella Cronologia e annullabile.
public enum AutoOrganizer {
    /// Regole adatte all'automatismo, limitate alle cartelle osservate.
    public static func automaticRules(
        _ ruleSet: RuleSet,
        watching folders: [String] = ["~/Downloads"]
    ) -> RuleSet {
        let rules = ruleSet.rules.compactMap { rule -> OrganizerRule? in
            guard rule.enabled, rule.isPreselected,
                  !rule.actions.contains(where: { $0.type == .trash }),
                  !rule.actions.isEmpty
            else { return nil }
            let watched = rule.sourceFolders.filter(folders.contains)
            guard !watched.isEmpty else { return nil }
            var copy = rule
            copy.sourceFolders = watched
            return copy
        }
        return RuleSet(version: ruleSet.version, rules: rules)
    }

    /// Il piano automatico per un'anteprima calcolata con `automaticRules`. `nil` se non c'è nulla da fare.
    /// - Parameters:
    ///   - onlyAddedAfter: solo i file arrivati dopo questa data (quelli già presenti si ordinano a mano).
    ///   - excluding: percorsi canonici da non toccare mai (ripristinati dalla Cronologia, tolti a mano in Anteprima).
    public static func plan(
        _ preview: OrganizerPreview,
        rules: RuleSet,
        onlyAddedAfter start: Date? = nil,
        excluding excluded: Set<String> = []
    ) -> ExecutionPlan? {
        let chosen = preview.defaultSelection(rules: rules.rules).filter { proposal in
            guard proposal.outcome != .trash else { return false }
            if let start, (proposal.file.added ?? proposal.file.created ?? .distantPast) <= start { return false }
            return !excluded.contains(SafetyGuard.canonicalPath(proposal.file.url))
        }
        guard !chosen.isEmpty else { return nil }
        let resolved = CollisionResolver.resolve(chosen).proposals
        guard !resolved.isEmpty else { return nil }
        let base = OrganizerPlanner.plan(resolved)
        return ExecutionPlan(module: .organizer, title: "Ordine automatico di Download",
                             detail: "\(resolved.count) file", items: base.items)
    }
}

/// App appena finite nel Cestino, per proporre di togliere anche i loro file.
public struct TrashedAppDetector: Sendable {
    public let trash: URL

    public init(trash: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash", directoryHint: .isDirectory)) {
        self.trash = trash
    }

    /// App (.app) nel Cestino arrivate dopo `date`, escluse quelle Apple.
    public func apps(addedSince date: Date) -> [InstalledApp] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }
        return children.compactMap { url in
            guard url.pathExtension.lowercased() == "app" else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let added = values?.addedToDirectoryDate ?? values?.contentModificationDate ?? .distantPast
            guard added > date, let app = PlistParser.app(at: url), !app.isAppleApp else { return nil }
            return app
        }
    }
}
