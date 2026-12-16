import Foundation

/// Un elemento da pulire.
public struct CleanerItem: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let sizeInBytes: Int64
    public let lastModified: Date?
}

/// Risultato della scansione di una voce.
public struct CleanerResult: Sendable, Identifiable, Hashable {
    public var id: String { target.id }
    public let target: CleanerTarget
    public let items: [CleanerItem]

    public var sizeInBytes: Int64 { items.reduce(0) { $0 + $1.sizeInBytes } }
}

/// Calcola cosa si può pulire. Non tocca nulla: produce solo l'elenco per l'anteprima.
public struct CleanerScanner: Sendable {
    public let settings: CleanerSettings
    public let safetyGuard: SafetyGuard
    /// App aperte: le loro cache e i loro log non si toccano.
    public let runningApps: OpenAppsSnapshot
    public let now: Date
    /// Nomi di cartella (minuscoli) che appartengono ad app aperte o protette.
    private let protectedNames: Set<String>

    public init(
        settings: CleanerSettings = .load(),
        safetyGuard: SafetyGuard = SafetyGuard(),
        runningApps: OpenAppsSnapshot = OpenAppsSnapshot(),
        now: Date = .now
    ) {
        self.settings = settings
        self.safetyGuard = safetyGuard
        self.runningApps = runningApps
        self.protectedNames = Self.folderNames(
            bundleIDs: runningApps.bundleIDs.union(settings.protectedBundleIDs), appNames: runningApps.names
        )
        self.now = now
    }

    public func scan(_ targets: [CleanerTarget]) async -> [CleanerResult] {
        let results = await withTaskGroup(of: CleanerResult.self) { group in
            for target in targets {
                group.addTask { CleanerResult(target: target, items: self.items(for: target)) }
            }
            var all: [CleanerResult] = []
            for await result in group { all.append(result) }
            return all
        }
        let order = Dictionary(uniqueKeysWithValues: targets.enumerated().map { ($1.id, $0) })
        return results.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    func items(for target: CleanerTarget) -> [CleanerItem] {
        let candidates: [URL]
        var ageDays = settings.minimumAgeDays
        // Per i file scaricati conta anche quando sono arrivati: un .dmg scaricato ieri
        // con data di modifica vecchia non è un "vecchio installer".
        var useArrivalDate = false
        switch target.source {
        case .contents(let folder, let excluded):
            candidates = children(of: folder).filter { url in
                let name = url.lastPathComponent.lowercased()
                return !excluded.contains { name.hasPrefix($0) } && !belongsToRunningOrProtectedApp(name)
            }
        case .files(let folders, let extensions, let olderThan):
            candidates = folders.flatMap(children(of:)).filter { extensions.contains($0.pathExtension.lowercased()) }
            ageDays = max(ageDays, olderThan)
            useArrivalDate = true
        case .paths(let urls):
            candidates = urls.filter(FileSystem.itemExists(at:))
        case .staleBuildArtifacts(let root, let olderThan):
            candidates = StaleArtifactFinder(now: now, olderThanDays: olderThan).find(in: root)
        }
        return candidates.compactMap { url -> CleanerItem? in
            guard safetyGuard.isAllowed(url), !isUserProtected(url) else { return nil }
            let modified = Self.modificationDate(url)
            let ageDate = useArrivalDate ? Self.arrivalDate(url) ?? modified : modified
            if ageDays > 0, let ageDate, now.timeIntervalSince(ageDate) < Double(ageDays) * 86_400 { return nil }
            let size = FileSystem.allocatedSize(of: url)
            guard size > 0 else { return nil }
            return CleanerItem(url: url, sizeInBytes: size, lastModified: modified)
        }
        .sorted { $0.sizeInBytes > $1.sizeInBytes }
    }

    private func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [])) ?? []
    }

    private func belongsToRunningOrProtectedApp(_ name: String) -> Bool {
        protectedNames.contains { name == $0 || name.hasPrefix($0 + ".") }
    }

    /// Non tutte le app usano il Bundle ID come nome di cartella: `com.google.Chrome` usa `Caches/Google`.
    /// Oltre al Bundle ID si confrontano quindi produttore, nome nel Bundle ID e nome dell'app.
    /// Nel dubbio si salta una cartella in più: è l'errore meno dannoso.
    static func folderNames(bundleIDs: Set<String>, appNames: Set<String>) -> Set<String> {
        var names = Set(appNames.map { $0.lowercased() })
        for id in bundleIDs.map({ $0.lowercased() }) {
            names.insert(id)
            let parts = id.split(separator: ".").map(String.init)
            guard parts.count >= 3, !id.hasPrefix("com.apple.") else { continue }
            names.insert(parts[1])
            names.formUnion(parts.dropFirst(2))
        }
        names.remove("")
        return names
    }

    private func isUserProtected(_ url: URL) -> Bool {
        let path = SafetyGuard.canonicalPath(url)
        return settings.expandedProtectedPaths().contains { SafetyGuard.path(path, isAtOrInside: $0) }
    }

    /// La più recente tra data di arrivo nella cartella e data di modifica.
    static func arrivalDate(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
        return [values?.addedToDirectoryDate, values?.contentModificationDate].compactMap { $0 }.max()
    }

    static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// Trova `node_modules`, `.venv`, `target`, `build` in progetti fermi da tempo.
struct StaleArtifactFinder {
    let now: Date
    let olderThanDays: Int
    var maxDepth = 5

    /// Nome cartella → file che deve esserci accanto perché sia davvero un artefatto di build.
    static let artifacts: [String: [String]] = [
        "node_modules": ["package.json"],
        ".venv": ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"],
        "venv": ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"],
        "target": ["Cargo.toml", "pom.xml"],
        "build": ["build.gradle", "build.gradle.kts", "CMakeLists.txt", "package.json"],
        ".build": ["Package.swift"],
    ]

    func find(in root: URL) -> [URL] {
        var found: [URL] = []
        walk(root, depth: 0, into: &found)
        return found
    }

    private func walk(_ folder: URL, depth: Int, into found: inout [URL]) {
        guard depth <= maxDepth,
              let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return }
        let names = Set(children.map(\.lastPathComponent))
        for child in children where FileSystem.isDirectory(child) {
            let name = child.lastPathComponent
            if let markers = Self.artifacts[name] {
                if markers.contains(where: names.contains), isStale(project: folder, skipping: Set(Self.artifacts.keys)) {
                    found.append(child)
                }
                continue // mai scendere dentro un artefatto
            }
            if name.hasPrefix(".") { continue } // .git e simili
            walk(child, depth: depth + 1, into: &found)
        }
    }

    /// Un progetto è fermo se nessun file (fino a 3 livelli, artefatti esclusi) è stato modificato di recente.
    func isStale(project: URL, skipping: Set<String>) -> Bool {
        let limit = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        func newest(_ folder: URL, depth: Int) -> Date? {
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
            var latest: Date?
            for child in children where !skipping.contains(child.lastPathComponent) && child.lastPathComponent != ".git" {
                let date: Date?
                if FileSystem.isDirectory(child) {
                    date = depth < 3 ? newest(child, depth: depth + 1) : CleanerScanner.modificationDate(child)
                } else {
                    date = CleanerScanner.modificationDate(child)
                }
                if let date, latest.map({ date > $0 }) ?? true { latest = date }
                if let latest, latest > limit { return latest } // basta un file recente
            }
            return latest
        }
        guard let latest = newest(project, depth: 0) else { return false }
        return latest <= limit
    }
}
