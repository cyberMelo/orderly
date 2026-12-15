import Foundation

/// Una cartella in cui le app lasciano file.
public struct LeftoverLocation: Sendable, Hashable {
    public let url: URL
    /// Nome leggibile, es. "Preferenze".
    public let label: String
    public let requiresAdmin: Bool
    /// Per LaunchAgents/LaunchDaemons: si leggono i plist per vedere se avviano l'app.
    public let inspectsLaunchPlists: Bool

    public init(url: URL, label: String, requiresAdmin: Bool, inspectsLaunchPlists: Bool = false) {
        self.url = url
        self.label = label
        self.requiresAdmin = requiresAdmin
        self.inspectsLaunchPlists = inspectsLaunchPlists
    }

    public static func defaults(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemLibrary: URL = URL(filePath: "/Library", directoryHint: .isDirectory)
    ) -> [LeftoverLocation] {
        let user: [(String, String, Bool)] = [
            ("Library/Application Support", "Dati dell'app", false),
            ("Library/Preferences", "Preferenze", false),
            ("Library/Caches", "Cache", false),
            ("Library/Containers", "Contenitore", false),
            ("Library/Group Containers", "Contenitore condiviso", false),
            ("Library/Saved Application State", "Stato delle finestre", false),
            ("Library/Logs", "Log", false),
            ("Library/WebKit", "Dati web", false),
            ("Library/HTTPStorages", "Dati di rete", false),
            ("Library/Cookies", "Cookie", false),
            ("Library/Application Scripts", "Script", false),
            ("Library/LaunchAgents", "Avvio automatico", true),
        ]
        let system: [(String, String, Bool)] = [
            ("Application Support", "Dati di sistema", false),
            ("Preferences", "Preferenze di sistema", false),
            ("Caches", "Cache di sistema", false),
            ("LaunchAgents", "Avvio automatico di sistema", true),
            ("LaunchDaemons", "Servizio di sistema", true),
            ("PrivilegedHelperTools", "Strumento con privilegi", false),
        ]
        return user.map { LeftoverLocation(url: home.appending(path: $0.0, directoryHint: .isDirectory), label: $0.1, requiresAdmin: false, inspectsLaunchPlists: $0.2) }
            + system.map { LeftoverLocation(url: systemLibrary.appending(path: $0.0, directoryHint: .isDirectory), label: $0.1, requiresAdmin: true, inspectsLaunchPlists: $0.2) }
    }
}

/// Un file o una cartella lasciata da un'app.
public struct Leftover: Sendable, Identifiable, Hashable {
    public enum Match: Sendable, Hashable {
        /// Il nome contiene esattamente il Bundle ID (match primario).
        case bundleIdentifier
        /// Il nome coincide esattamente con il nome dell'app (match secondario).
        case appName
        /// Un plist di avvio che lancia un eseguibile dentro l'app.
        case launchTarget
    }

    public var id: URL { url }
    public let url: URL
    public let location: LeftoverLocation
    public let match: Match
    public let sizeInBytes: Int64

    public var requiresAdmin: Bool { location.requiresAdmin }

    /// Spiegazione leggibile del motivo del match.
    public var reason: String {
        switch match {
        case .bundleIdentifier: "\(location.label): appartiene all'app (stesso identificativo)"
        case .appName: "\(location.label): ha lo stesso nome dell'app"
        case .launchTarget: "\(location.label): avvia un programma contenuto nell'app"
        }
    }
}

/// Trova i file collegati a un'app, evitando i falsi positivi.
public struct LeftoverFinder: Sendable {
    /// Nomi troppo generici per un match per nome.
    static let genericNames: Set<String> = [
        "notes", "mail", "core", "helper", "helpers", "update", "updater", "updates", "agent", "app", "apps",
        "data", "cache", "caches", "logs", "log", "support", "shared", "common", "plugins", "plugin",
        "settings", "preferences", "launcher", "service", "services", "daemon", "tools", "utility",
        "utilities", "assistant", "browser", "player", "editor", "manager", "music", "photos", "calendar",
        "reminders", "messages", "safari", "finder", "terminal", "preview", "books", "news", "stocks",
        "maps", "clock", "weather", "camera", "contacts", "default", "config", "library", "temp", "user",
        "users", "system", "google", "microsoft", "adobe", "apple", "mozilla", "crashreporter",
        "crash reports", "diagnostics", "installer", "uninstaller", "setup", "documents", "downloads",
    ]
    static let minimumNameLength = 5

    public let locations: [LeftoverLocation]

    public init(locations: [LeftoverLocation] = LeftoverLocation.defaults()) {
        self.locations = locations
    }

    /// Cerca in parallelo in tutte le cartelle. `installed` serve a escludere i file di altre app
    /// il cui Bundle ID inizia con quello di `app` (es. `com.google.Chrome.canary` per `com.google.Chrome`).
    public func leftovers(for app: InstalledApp, installed: [InstalledApp]) async -> [Leftover] {
        guard !app.isAppleApp else { return [] }
        let prefix = app.bundleIdentifier.lowercased() + "."
        let otherIDs = installed.map { $0.bundleIdentifier.lowercased() }.filter { $0.hasPrefix(prefix) }
        let results = await withTaskGroup(of: [Leftover].self) { group in
            for location in locations {
                group.addTask { Self.scan(location, for: app) }
            }
            var all: [Leftover] = []
            for await found in group { all.append(contentsOf: found) }
            return all.filter { leftover in
                let name = leftover.url.lastPathComponent.lowercased()
                return !otherIDs.contains { Self.matchesBundleIdentifier(name, $0) }
            }
        }
        return (results + helperTools(launchedBy: results)).sorted { $0.url.path(percentEncoded: false) < $1.url.path(percentEncoded: false) }
    }

    /// Gli strumenti con privilegi (es. /Library/PrivilegedHelperTools/com.vendor.Helper) avviati da un plist
    /// di avvio già riconosciuto come residuo. Spesso hanno un nome di sviluppatore, non dell'app.
    func helperTools(launchedBy found: [Leftover]) -> [Leftover] {
        let known = Set(found.map { SafetyGuard.canonicalPath($0.url) })
        var helpers: [Leftover] = []
        for leftover in found where leftover.location.inspectsLaunchPlists {
            for program in Self.programs(inLaunchPlist: leftover.url) {
                let url = URL(filePath: program)
                let path = SafetyGuard.canonicalPath(url)
                guard !known.contains(path), FileSystem.itemExists(at: url),
                      !helpers.contains(where: { SafetyGuard.canonicalPath($0.url) == path }),
                      let location = locations.first(where: { $0.label != leftover.location.label && SafetyGuard.path(path, isInside: SafetyGuard.canonicalPath($0.url)) })
                else { continue }
                helpers.append(Leftover(url: url, location: location, match: .launchTarget, sizeInBytes: FileSystem.allocatedSize(of: url)))
            }
        }
        return helpers
    }

    static func scan(_ location: LeftoverLocation, for app: InstalledApp) -> [Leftover] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: location.url, includingPropertiesForKeys: nil, options: []
        ) else { return [] }
        let appPath = SafetyGuard.canonicalPath(app.url)
        var found: [Leftover] = []
        for child in children {
            let match: Leftover.Match?
            if let m = matchByName(child.lastPathComponent, isDirectory: FileSystem.isDirectory(child), app: app) {
                match = m
            } else if location.inspectsLaunchPlists, launchPlist(child, belongsTo: app, appPath: appPath) {
                match = .launchTarget
            } else {
                match = nil
            }
            if let match {
                found.append(Leftover(url: child, location: location, match: match,
                                      sizeInBytes: FileSystem.allocatedSize(of: child)))
            }
        }
        return found
    }

    /// Match primario per Bundle ID, secondario per nome esatto. Mai sottostringhe.
    static func matchByName(_ rawName: String, isDirectory: Bool, app: InstalledApp) -> Leftover.Match? {
        let name = rawName.lowercased()
        let bundleID = app.bundleIdentifier.lowercased()
        if name.hasPrefix("com.apple.") { return nil }

        if matchesBundleIdentifier(name, bundleID) { return .bundleIdentifier }

        // Match per nome: solo uguaglianza esatta, nomi lunghi e non generici.
        let stem = isDirectory ? name : (name as NSString).deletingPathExtension
        for candidate in app.candidateNames {
            let candidate = candidate.lowercased()
            guard candidate.count >= minimumNameLength, !genericNames.contains(candidate) else { continue }
            if stem == candidate { return .appName }
        }
        return nil
    }

    /// `com.spotify.client`, `com.spotify.client.plist`, `com.spotify.client.helper`,
    /// `TEAMID1234.com.spotify.client`: sì. `com.spotify.clientx`, `com.spotify`: no.
    static func matchesBundleIdentifier(_ name: String, _ bundleID: String) -> Bool {
        guard bundleID.split(separator: ".").count >= 2 else { return false }
        if name == bundleID || name.hasPrefix(bundleID + ".") || name.hasPrefix(bundleID + "_") {
            return true
        }
        // Contenitori di gruppo: prefisso del Team ID (10 caratteri alfanumerici).
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0].count == 10, parts[0].allSatisfy({ $0.isLetter || $0.isNumber }) {
            let rest = parts[1]
            return rest == bundleID || rest.hasPrefix(bundleID + ".")
        }
        return false
    }

    /// `true` se il plist di avvio dichiara l'app (`AssociatedBundleIdentifiers`)
    /// o lancia un eseguibile dentro il suo bundle.
    static func launchPlist(_ url: URL, belongsTo app: InstalledApp, appPath: String) -> Bool {
        guard url.pathExtension.lowercased() == "plist", let plist = PlistParser.dictionary(at: url) else { return false }
        let bundleID = app.bundleIdentifier.lowercased()
        var associated: [String] = []
        if let list = plist["AssociatedBundleIdentifiers"] as? [String] { associated = list }
        if let single = plist["AssociatedBundleIdentifiers"] as? String { associated = [single] }
        if !associated.isEmpty {
            // Un servizio dichiarato da più app è condiviso: lo si propone solo se appartiene
            // esclusivamente a questa app (o a suoi componenti), mai se lo usano anche altre.
            let ids = associated.map { $0.lowercased() }
            guard ids.contains(bundleID) else { return false }
            return ids.allSatisfy { $0 == bundleID || $0.hasPrefix(bundleID + ".") }
        }
        return programs(inLaunchPlist: url, plist: plist).contains { program in
            SafetyGuard.path(SafetyGuard.canonicalPath(URL(filePath: program)), isInside: appPath)
        }
    }

    /// Percorsi assoluti dei programmi avviati da un plist di avvio.
    static func programs(inLaunchPlist url: URL, plist: [String: Any]? = nil) -> [String] {
        guard let plist = plist ?? PlistParser.dictionary(at: url) else { return [] }
        var programs: [String] = []
        if let program = plist["Program"] as? String { programs.append(program) }
        if let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first { programs.append(first) }
        return programs.filter { $0.hasPrefix("/") }
    }
}
