import CoreServices
import Foundation

/// Indicizza le app installate (escluse quelle Apple e di sistema).
public struct AppScanner: Sendable {
    public let searchFolders: [URL]

    public init(searchFolders: [URL]? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.searchFolders = searchFolders ?? [
            URL(filePath: "/Applications", directoryHint: .isDirectory),
            home.appending(path: "Applications", directoryHint: .isDirectory),
        ]
    }

    /// Bundle .app nelle cartelle di ricerca e nelle loro sottocartelle di primo livello.
    public func appBundles() -> [URL] {
        let fm = FileManager.default
        var bundles: [URL] = []
        for folder in searchFolders {
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for child in children {
                if child.pathExtension.lowercased() == "app" {
                    bundles.append(child)
                } else if FileSystem.isDirectory(child),
                          let nested = try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    bundles.append(contentsOf: nested.filter { $0.pathExtension.lowercased() == "app" })
                }
            }
        }
        return bundles
    }

    /// Scansiona le app. Dimensioni e ultimo utilizzo si calcolano in parallelo.
    public func scan(includeDetails: Bool = true) async -> [InstalledApp] {
        let apps = appBundles()
            .compactMap(PlistParser.app(at:))
            .filter { !$0.isAppleApp && !SafetyGuard.path(SafetyGuard.canonicalPath($0.url), isInside: "/System") }
        guard includeDetails else { return apps.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

        let detailed = await withTaskGroup(of: InstalledApp.self) { group in
            for app in apps {
                group.addTask {
                    var app = app
                    app.sizeInBytes = FileSystem.allocatedSize(of: app.url)
                    app.lastUsedDate = Self.lastUsedDate(of: app.url)
                    return app
                }
            }
            var results: [InstalledApp] = []
            for await app in group { results.append(app) }
            return results
        }
        return detailed.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Bundle ID (minuscoli) dell'app e di tutti i componenti al suo interno: helper, aggiornatori, framework.
    /// Spesso hanno un identificativo che non inizia con quello dell'app (es. `us.zoom.ZoomClips` in `us.zoom.xos`).
    public static func embeddedBundleIdentifiers(in bundleURL: URL) -> Set<String> {
        guard let enumerator = FileManager.default.enumerator(at: bundleURL, includingPropertiesForKeys: nil) else { return [] }
        var identifiers: Set<String> = []
        for case let url as URL in enumerator where url.lastPathComponent == "Info.plist" {
            if let identifier = PlistParser.dictionary(at: url)?["CFBundleIdentifier"] as? String {
                identifiers.insert(identifier.lowercased())
            }
        }
        return identifiers
    }

    /// Data di ultimo utilizzo da Spotlight, se disponibile.
    public static func lastUsedDate(of url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
