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
        return results.sorted { $0.url.path(percentEncoded: false) < $1.url.path(percentEncoded: false) }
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
            } else if location.inspectsLaunchPlists, launchPlist(child, launches: appPath) {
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

    /// `true` se il plist di avvio lancia un eseguibile dentro il bundle dell'app.
    static func launchPlist(_ url: URL, launches appPath: String) -> Bool {
        guard url.pathExtension.lowercased() == "plist", let plist = PlistParser.dictionary(at: url) else { return false }
        var programs: [String] = []
        if let program = plist["Program"] as? String { programs.append(program) }
        if let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first { programs.append(first) }
        return programs.contains { program in
            guard program.hasPrefix("/") else { return false }
            return SafetyGuard.path(SafetyGuard.canonicalPath(URL(filePath: program)), isInside: appPath)
        }
    }
}
