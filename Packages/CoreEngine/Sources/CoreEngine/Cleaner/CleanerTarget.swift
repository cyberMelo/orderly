import Foundation

public enum CleanerCategory: String, Sendable, CaseIterable, Codable {
    /// Pulizia Sicura: consigliata, preselezionabile.
    case safe
    /// Recupero Spazio Extra: da controllare prima.
    case moderate
    /// Strumenti Sviluppatore: per utenti esperti.
    case developer

    public var title: String {
        switch self {
        case .safe: "Pulizia Sicura"
        case .moderate: "Recupero Spazio Extra"
        case .developer: "Strumenti Sviluppatore"
        }
    }

    public var badge: String {
        switch self {
        case .safe: "Consigliato"
        case .moderate: "Controlla prima"
        case .developer: "Power User"
        }
    }

    public var risk: RiskLevel {
        switch self {
        case .safe: .safe
        case .moderate: .moderate
        case .developer: .developer
        }
    }
}

/// Una voce della Pulizia Disco: cosa si cerca e dove.
public struct CleanerTarget: Sendable, Identifiable, Hashable {
    public enum Source: Sendable, Hashable {
        /// Ogni elemento direttamente dentro la cartella (la cartella resta).
        case contents(of: URL, excludingPrefixes: [String] = [])
        /// File con queste estensioni direttamente dentro le cartelle, più vecchi di N giorni.
        case files(in: [URL], extensions: Set<String>, olderThanDays: Int)
        /// Cartelle precise (se esistono), spostate per intero.
        case paths([URL])
        /// Cartelle di build in progetti non toccati da N giorni.
        case staleBuildArtifacts(root: URL, olderThanDays: Int)
    }

    public let id: String
    public let title: String
    /// Spiegazione breve, in italiano semplice.
    public let note: String
    public let category: CleanerCategory
    public let source: Source
    /// Le voci "manuali" non vengono mai selezionate automaticamente (es. Archivi di Xcode).
    public let manualOnly: Bool

    public init(id: String, title: String, note: String, category: CleanerCategory, source: Source, manualOnly: Bool = false) {
        self.id = id
        self.title = title
        self.note = note
        self.category = category
        self.source = source
        self.manualOnly = manualOnly
    }

    /// Percorso da mostrare nella UI.
    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        func tilde(_ url: URL) -> String {
            let path = url.path(percentEncoded: false)
            return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : path
        }
        switch source {
        case .contents(let url, _): return tilde(url)
        case .files(let urls, _, _): return urls.map(tilde).joined(separator: ", ")
        case .paths(let urls): return urls.map(tilde).joined(separator: ", ")
        case .staleBuildArtifacts(let root, _): return tilde(root)
        }
    }
}

extension CleanerTarget {
    /// Prefissi di cache mai toccati: sistema e dati che macOS non ricrea volentieri.
    static let protectedCachePrefixes = [
        "com.apple.", "cloudkit", "familycircle", "geoservices", "metadata", "com.crashlytics",
        // Servizi di macOS senza prefisso com.apple:
        "passkit", "gamekit", "animoji", "askpermissiond", "mbuseragent",
        // Gestite dalla sezione Sviluppatore:
        "homebrew", "pip", "yarn", "com.microsoft.vscode.shipit",
    ]

    /// Elenco standard delle voci, costruito sulla home indicata.
    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser, settings: CleanerSettings = CleanerSettings()) -> [CleanerTarget] {
        func h(_ path: String) -> URL { home.appending(path: path, directoryHint: .isDirectory) }
        var targets: [CleanerTarget] = [
            CleanerTarget(
                id: "user-caches", title: "Cache delle app",
                note: "File temporanei che le app ricreano da sole quando servono.",
                category: .safe, source: .contents(of: h("Library/Caches"), excludingPrefixes: protectedCachePrefixes)
            ),
            CleanerTarget(
                id: "user-logs", title: "Log e rapporti diagnostici",
                note: "Registri delle app e rapporti sugli arresti: utili solo per il supporto tecnico.",
                category: .safe, source: .contents(of: h("Library/Logs"), excludingPrefixes: ["com.apple."])
            ),
            CleanerTarget(
                id: "old-installers", title: "Vecchi installer",
                note: "File .dmg e .pkg in Download e Scrivania più vecchi di \(settings.installerAgeDays) giorni: di solito l'app è già installata.",
                category: .safe,
                source: .files(in: [h("Downloads"), h("Desktop")], extensions: ["dmg", "pkg", "mpkg"], olderThanDays: settings.installerAgeDays)
            ),
            CleanerTarget(
                id: "disk-images", title: "Immagini disco",
                note: "File .iso e .img in Download e Scrivania: spesso sono sistemi operativi da conservare. Scegli tu.",
                category: .moderate,
                source: .files(in: [h("Downloads"), h("Desktop")], extensions: ["iso", "img"], olderThanDays: settings.installerAgeDays),
                manualOnly: true
            ),
            CleanerTarget(
                id: "mail-downloads", title: "Allegati aperti da Mail",
                note: "Copie degli allegati che hai aperto: gli originali restano nelle email.",
                category: .safe, source: .contents(of: h("Library/Containers/com.apple.mail/Data/Library/Mail Downloads"))
            ),
            CleanerTarget(
                id: "ios-backups", title: "Backup di iPhone e iPad",
                note: "Backup locali dei dispositivi. Controlla la data: tieni quelli che ti servono.",
                category: .moderate, source: .contents(of: h("Library/Application Support/MobileSync/Backup")), manualOnly: true
            ),
            CleanerTarget(
                id: "xcode-derived-data", title: "Xcode: DerivedData",
                note: "Risultati di compilazione: Xcode li ricrea alla prossima build.",
                category: .developer, source: .contents(of: h("Library/Developer/Xcode/DerivedData"))
            ),
            CleanerTarget(
                id: "xcode-archives", title: "Xcode: Archivi",
                note: "Versioni archiviate delle tue app. Servono per i simboli di debug: scegli tu quali togliere.",
                category: .developer, source: .contents(of: h("Library/Developer/Xcode/Archives")), manualOnly: true
            ),
            CleanerTarget(
                id: "simulator-caches", title: "Cache dei Simulatori",
                note: "Cache dei simulatori iOS: vengono ricreate automaticamente.",
                category: .developer, source: .contents(of: h("Library/Developer/CoreSimulator/Caches"))
            ),
            CleanerTarget(
                id: "package-caches", title: "Cache dei gestori di pacchetti",
                note: "Download già usati da Homebrew, npm, Yarn, pnpm e pip: si riscaricano se servono.",
                category: .developer,
                source: .paths([
                    h("Library/Caches/Homebrew"), h(".npm/_cacache"), h("Library/Caches/Yarn"),
                    h("Library/pnpm/store"), h("Library/Caches/pip"),
                ])
            ),
            CleanerTarget(
                id: "gradle-caches", title: "Cache di Gradle",
                note: "Dipendenze e build di Gradle: si riscaricano alla prossima build.",
                category: .developer, source: .paths([h(".gradle/caches")])
            ),
            CleanerTarget(
                id: "maven-repository", title: "Repository locale di Maven",
                note: "Dipendenze Java scaricate: la prossima build sarà più lenta.",
                category: .developer, source: .paths([h(".m2/repository")]), manualOnly: true
            ),
        ]
        if let folder = settings.projectsFolder, !folder.isEmpty {
            targets.append(CleanerTarget(
                id: "stale-build-artifacts", title: "File di build di progetti fermi",
                note: "node_modules, .venv, target e build in progetti non modificati da \(settings.staleProjectDays) giorni.",
                category: .developer,
                source: .staleBuildArtifacts(root: URL(filePath: (folder as NSString).expandingTildeInPath, directoryHint: .isDirectory), olderThanDays: settings.staleProjectDays)
            ))
        }
        return targets
    }
}
