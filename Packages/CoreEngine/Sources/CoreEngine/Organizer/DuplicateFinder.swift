import CryptoKit
import Foundation

/// Un file in un gruppo di duplicati.
public struct DuplicateFile: Sendable, Equatable, Identifiable {
    public var id: URL { url }
    public let url: URL
    public let sizeInBytes: Int64
    public let created: Date?
    public let modified: Date?

    public init(url: URL, sizeInBytes: Int64, created: Date? = nil, modified: Date? = nil) {
        self.url = url
        self.sizeInBytes = sizeInBytes
        self.created = created
        self.modified = modified
    }
}

/// File con contenuto identico byte per byte.
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    /// SHA-256 completo del contenuto.
    public let id: String
    public let sizeInBytes: Int64
    /// Tutti i file, con l'originale proposto per primo.
    public let files: [DuplicateFile]

    public init(id: String, sizeInBytes: Int64, files: [DuplicateFile]) {
        precondition(!files.isEmpty)
        self.id = id
        self.sizeInBytes = sizeInBytes
        self.files = files
    }

    public var original: DuplicateFile { files[0] }
    public var duplicates: [DuplicateFile] { Array(files.dropFirst()) }
    /// Spazio recuperabile tenendo un solo file.
    public var reclaimableBytes: Int64 { sizeInBytes * Int64(files.count - 1) }

    /// Copie evidenti: ogni copia ha un nome da copia ("(1)", "copia") o sta nella stessa cartella dell'originale.
    /// Gli altri gruppi (es. lo stesso file in due progetti) possono essere copie volute.
    public var isObviousCopy: Bool {
        let folder = SafetyGuard.canonicalPath(original.url.deletingLastPathComponent())
        return duplicates.allSatisfy { file in
            DuplicateFinder.looksLikeCopy(file.url.lastPathComponent)
                || SafetyGuard.canonicalPath(file.url.deletingLastPathComponent()) == folder
        }
    }
}

/// Esito completo di una ricerca.
public struct DuplicateSearchResult: Sendable, Equatable {
    public let groups: [DuplicateGroup]
    /// File su iCloud non scaricati sul Mac: non letti, per non scaricarli.
    public let skippedCloudFiles: Int

    public init(groups: [DuplicateGroup], skippedCloudFiles: Int = 0) {
        self.groups = groups
        self.skippedCloudFiles = skippedCloudFiles
    }
}

/// Avanzamento della ricerca, per la UI.
public struct DuplicateProgress: Sendable, Equatable {
    public enum Stage: Int, Sendable { case listing = 1, quickHash, fullHash }
    public let stage: Stage
    public let processed: Int
    public let total: Int

    public var description: String {
        switch stage {
        case .listing: "Elenco dei file… \(processed)"
        case .quickHash: "Confronto rapido \(processed) di \(total)"
        case .fullHash: "Verifica completa \(processed) di \(total)"
        }
    }
}

/// Ricerca duplicati in 3 stadi:
/// 1. stessa dimensione esatta (esclusi file vuoti e dimensioni uniche);
/// 2. SHA-256 dei primi e degli ultimi 4 KB;
/// 3. SHA-256 completo solo sui candidati rimasti.
public struct DuplicateFinder: Sendable {
    public static let edgeBytes = 4096
    /// Cartelle di dipendenze e build: piene di copie volute, non si confrontano.
    public static let generatedFolders: Set<String> = ["node_modules", "Pods", "DerivedData", "bower_components", "__pycache__"]
    /// Cartelle di output saltate solo se accanto c'è un file di progetto:
    /// "build" e "out" sono nomi comuni anche fuori dai progetti.
    public static let projectOutputFolders: Set<String> = ["out", "build", "dist", "target"]
    static let projectMarkers = ["package.json", "tsconfig.json", "Cargo.toml", "pom.xml", "build.gradle", "build.gradle.kts",
                                 "CMakeLists.txt", "Makefile", "Package.swift", "pyproject.toml", "setup.py", "go.mod"]

    /// `true` se la cartella va saltata nella ricerca dei duplicati.
    static func isGeneratedFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if generatedFolders.contains(name) { return true }
        guard projectOutputFolders.contains(name) else { return false }
        let parent = url.deletingLastPathComponent()
        return projectMarkers.contains { FileSystem.itemExists(at: parent.appending(path: $0)) }
    }

    public let safetyGuard: SafetyGuard
    /// File più piccoli di così non vengono considerati.
    public let minimumSize: Int64

    public init(safetyGuard: SafetyGuard = SafetyGuard(), minimumSize: Int64 = 1) {
        self.safetyGuard = safetyGuard
        self.minimumSize = max(1, minimumSize)
    }

    public func find(
        in folders: [URL],
        progress: (@Sendable (DuplicateProgress) -> Void)? = nil
    ) async -> [DuplicateGroup] {
        await search(in: folders, progress: progress).groups
    }

    public func search(
        in folders: [URL],
        progress: (@Sendable (DuplicateProgress) -> Void)? = nil
    ) async -> DuplicateSearchResult {
        // Stadio 1: per dimensione.
        let (files, skippedCloud) = list(folders, progress: progress)
        var bySize: [Int64: [DuplicateFile]] = [:]
        for file in files { bySize[file.sizeInBytes, default: []].append(file) }
        let sameSize = bySize.values.filter { $0.count > 1 }

        // Stadio 2: inizio + fine.
        let quickTotal = sameSize.reduce(0) { $0 + $1.count }
        var quickDone = 0
        var candidates: [[DuplicateFile]] = []
        for group in sameSize {
            if Task.isCancelled { return DuplicateSearchResult(groups: []) }
            var byQuick: [String: [DuplicateFile]] = [:]
            for file in group {
                if let hash = Self.quickHash(file.url, size: file.sizeInBytes) {
                    byQuick[hash, default: []].append(file)
                }
                quickDone += 1
                if quickDone % 50 == 0 { progress?(.init(stage: .quickHash, processed: quickDone, total: quickTotal)) }
            }
            candidates += byQuick.values.filter { $0.count > 1 }
        }

        // Stadio 3: contenuto completo.
        let fullTotal = candidates.reduce(0) { $0 + $1.count }
        var fullDone = 0
        var groups: [DuplicateGroup] = []
        for group in candidates {
            var byFull: [String: [DuplicateFile]] = [:]
            for file in group {
                if Task.isCancelled { return DuplicateSearchResult(groups: []) }
                // File piccoli: l'hash rapido copre già tutto il contenuto.
                if let hash = Self.fullHash(file.url) {
                    byFull[hash, default: []].append(file)
                }
                fullDone += 1
                progress?(.init(stage: .fullHash, processed: fullDone, total: fullTotal))
            }
            for (hash, same) in byFull where same.count > 1 {
                groups.append(DuplicateGroup(id: hash, sizeInBytes: same[0].sizeInBytes, files: Self.ordered(same)))
            }
        }
        let sorted = groups.sorted { ($0.reclaimableBytes, $0.original.url.path(percentEncoded: false)) > ($1.reclaimableBytes, $1.original.url.path(percentEncoded: false)) }
        return DuplicateSearchResult(groups: sorted, skippedCloudFiles: skippedCloud)
    }

    /// Elenca i file (anche nelle sottocartelle), senza entrare nei pacchetti (.app, .photoslibrary...)
    /// e contando una sola volta i file con più collegamenti fisici.
    func list(_ folders: [URL], progress: (@Sendable (DuplicateProgress) -> Void)?) -> ([DuplicateFile], Int) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey,
                                      .contentModificationDateKey, .fileResourceIdentifierKey,
                                      .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        var seen = Set<String>()
        var result: [DuplicateFile] = []
        var skippedCloud = 0
        for folder in folders {
            guard let enumerator = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                if Task.isCancelled { return ([], skippedCloud) }
                if FileSystem.isDirectory(url), Self.isGeneratedFolder(url) {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, Int64(size) >= minimumSize,
                      !OrganizerScanner.partialExtensions.contains(url.pathExtension.lowercased())
                else { continue }
                let identity = values.fileResourceIdentifier.map { String(describing: $0) } ?? SafetyGuard.canonicalPath(url)
                guard seen.insert(identity).inserted else { continue }
                // Su iCloud con "Ottimizza spazio" il file può essere solo un segnaposto:
                // leggerlo lo scaricherebbe, occupando proprio lo spazio da liberare.
                if Self.isCloudPlaceholder(values) {
                    skippedCloud += 1
                    continue
                }
                guard (try? safetyGuard.validate(url)) != nil else { continue }
                result.append(DuplicateFile(url: url, sizeInBytes: Int64(size), created: values.creationDate,
                                            modified: values.contentModificationDate))
                if result.count % 500 == 0 { progress?(.init(stage: .listing, processed: result.count, total: 0)) }
            }
        }
        return (result, skippedCloud)
    }

    static func isCloudPlaceholder(_ values: URLResourceValues) -> Bool {
        guard values.isUbiquitousItem == true else { return false }
        return values.ubiquitousItemDownloadingStatus != .current
    }

    /// L'originale proposto: niente "copia"/"(1)" nel nome, poi il più vecchio, poi il percorso più corto.
    static func ordered(_ files: [DuplicateFile]) -> [DuplicateFile] {
        files.sorted { a, b in
            let copyA = looksLikeCopy(a.url.lastPathComponent)
            let copyB = looksLikeCopy(b.url.lastPathComponent)
            if copyA != copyB { return !copyA }
            let dateA = a.created ?? a.modified ?? .distantFuture
            let dateB = b.created ?? b.modified ?? .distantFuture
            if dateA != dateB { return dateA < dateB }
            let pathA = a.url.path(percentEncoded: false)
            let pathB = b.url.path(percentEncoded: false)
            if pathA.count != pathB.count { return pathA.count < pathB.count }
            return pathA < pathB
        }
    }

    public static func looksLikeCopy(_ name: String) -> Bool {
        let base = FileClassifier.baseName(of: name).lowercased()
        if base.range(of: #" \(\d+\)$"#, options: .regularExpression) != nil { return true }
        if base.range(of: #"[ _-](copia|copy)( \d+)?$"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func quickHash(_ url: URL, size: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            let head = try handle.read(upToCount: edgeBytes) ?? Data()
            hasher.update(data: head)
            if size > Int64(edgeBytes * 2) {
                try handle.seek(toOffset: UInt64(size - Int64(edgeBytes)))
                hasher.update(data: try handle.read(upToCount: edgeBytes) ?? Data())
            } else if size > Int64(edgeBytes) {
                hasher.update(data: try handle.readToEnd() ?? Data())
            }
        } catch {
            return nil
        }
        return hex(hasher.finalize())
    }

    static func fullHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                if Task.isCancelled { return nil }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
