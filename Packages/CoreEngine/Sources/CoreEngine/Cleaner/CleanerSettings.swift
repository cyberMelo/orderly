import Foundation

/// Preferenze della Pulizia Disco, salvate in JSON leggibile.
public struct CleanerSettings: Codable, Sendable, Equatable {
    /// Percorsi mai toccati (anche le sottocartelle).
    public var protectedPaths: [String]
    /// Bundle ID le cui cache non vanno mai toccate.
    public var protectedBundleIDs: [String]
    /// Pulisci solo elementi non modificati da almeno N giorni (0 = nessun limite).
    public var minimumAgeDays: Int
    /// Età minima dei vecchi installer in Download e Scrivania.
    public var installerAgeDays: Int
    /// Cartella dei progetti per la ricerca dei file di build dimenticati (nil = disattivata).
    public var projectsFolder: String?
    /// Progetti non modificati da almeno N giorni.
    public var staleProjectDays: Int

    public init(
        protectedPaths: [String] = [],
        protectedBundleIDs: [String] = [],
        minimumAgeDays: Int = 0,
        installerAgeDays: Int = 7,
        projectsFolder: String? = nil,
        staleProjectDays: Int = 60
    ) {
        self.protectedPaths = protectedPaths
        self.protectedBundleIDs = protectedBundleIDs
        self.minimumAgeDays = minimumAgeDays
        self.installerAgeDays = installerAgeDays
        self.projectsFolder = projectsFolder
        self.staleProjectDays = staleProjectDays
    }

    public static func fileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        OrderlyPaths.supportDirectory(home: home).appending(path: "cleaner.json")
    }

    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> CleanerSettings {
        guard let data = try? Data(contentsOf: fileURL(home: home)),
              let settings = try? JSONDecoder().decode(CleanerSettings.self, from: data)
        else { return CleanerSettings() }
        return settings
    }

    public func save(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = Self.fileURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    func expandedProtectedPaths() -> [String] {
        protectedPaths.map { SafetyGuard.canonicalPath(URL(filePath: ($0 as NSString).expandingTildeInPath)) }
    }
}
