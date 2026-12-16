import Foundation

/// Un file grande, da controllare a mano.
public struct LargeFile: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let sizeInBytes: Int64
    public let modified: Date?
    /// Ultimo utilizzo secondo Spotlight, se noto.
    public let lastUsed: Date?
}

/// Elenca i file più grandi di una soglia, anche nelle sottocartelle.
/// Stessi criteri della ricerca duplicati: niente pacchetti, niente cartelle di build,
/// niente segnaposto iCloud (non si scaricano), niente percorsi protetti.
public struct LargeFileFinder: Sendable {
    public static let defaultThreshold: Int64 = 50 * 1024 * 1024

    public let safetyGuard: SafetyGuard
    public let threshold: Int64

    public init(safetyGuard: SafetyGuard = SafetyGuard(), threshold: Int64 = LargeFileFinder.defaultThreshold) {
        self.safetyGuard = safetyGuard
        self.threshold = threshold
    }

    public struct Result: Sendable {
        public let files: [LargeFile]
        public let skippedCloudFiles: Int
    }

    public func search(in folders: [URL]) -> Result {
        let (files, skipped) = DuplicateFinder(safetyGuard: safetyGuard, minimumSize: threshold).list(folders, progress: nil)
        let large = files
            .map { LargeFile(url: $0.url, sizeInBytes: $0.sizeInBytes, modified: $0.modified,
                             lastUsed: FileFacts.lastOpenedDate($0.url)) }
            .sorted { $0.sizeInBytes > $1.sizeInBytes }
        return Result(files: large, skippedCloudFiles: skipped)
    }

    /// Piano per mandare nel Cestino i file scelti. Sempre ripristinabile.
    public static func trashPlan(_ files: [LargeFile]) -> ExecutionPlan {
        let items = files.map {
            ExecutionItem(source: $0.url, action: .trash, sizeInBytes: $0.sizeInBytes, risk: .moderate,
                          reason: "File grande scelto da te")
        }
        return ExecutionPlan(module: .organizer, title: "Sposta \(items.count) file grandi nel Cestino",
                             detail: "File grandi", items: items)
    }
}
