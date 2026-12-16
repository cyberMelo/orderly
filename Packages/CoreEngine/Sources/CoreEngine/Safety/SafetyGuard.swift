import Foundation

/// Blocca a livello di codice qualunque operazione su percorsi critici.
/// Ogni sorgente e ogni destinazione passa da qui prima di essere toccata.
public struct SafetyGuard: Sendable {
    public enum Violation: Error, Equatable, Sendable, LocalizedError {
        case notAFileURL(String)
        case invalidPath(String)
        case protectedLocation(String)
        case insideProtectedArea(path: String, area: String)
        case systemApplication(String)
        case userProtected(String)
        case orderlyData(String)

        public var errorDescription: String? {
            switch self {
            case .notAFileURL(let p): "\(p) non è un percorso valido."
            case .invalidPath(let p): "Il percorso \(p) contiene caratteri non ammessi."
            case .protectedLocation(let p): "\(p) è una cartella di sistema protetta."
            case .insideProtectedArea(let p, let area): "\(p) si trova in un'area protetta (\(area))."
            case .systemApplication(let p): "\(p) è un'app di sistema Apple e non si può rimuovere."
            case .userProtected(let p): "\(p) è nella tua lista dei percorsi protetti."
            case .orderlyData(let p): "\(p) contiene i dati di Orderly."
            }
        }
    }

    /// Cartelle che non si possono mai toccare in sé (il loro contenuto, a volte, sì).
    static let protectedSystemRoots: Set<String> = [
        "/", "/System", "/Library", "/Applications", "/Users", "/Volumes", "/Network",
        "/private", "/private/var", "/private/tmp", "/private/etc",
        "/var", "/tmp", "/etc", "/opt", "/opt/homebrew", "/cores", "/dev", "/usr", "/bin", "/sbin",
        "/Library/Application Support", "/Library/Preferences", "/Library/Caches",
        "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
        "/Library/Frameworks", "/Library/Logs",
    ]

    /// Aree in cui niente, a nessuna profondità, si può toccare (incluso ciò che SIP protegge).
    static let protectedSystemSubtrees: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/dev", "/etc",
        "/private/etc", "/private/var/db", "/private/var/root", "/private/var/vm",
        "/private/var/protected", "/Library/Apple", "/Library/Keychains",
    ]

    /// Sottocartelle della home che non si possono mai toccare in sé.
    static let protectedHomeRoots: [String] = [
        "", "Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
        "Public", "Applications", ".Trash",
        "Library/Application Support", "Library/Preferences", "Library/Caches",
        "Library/Containers", "Library/Group Containers", "Library/Logs",
        "Library/Mobile Documents", "Library/CloudStorage", "Library/LaunchAgents",
        "Library/Saved Application State", "Library/Developer",
    ]

    /// Aree della home in cui niente si può toccare.
    static let protectedHomeSubtrees: [String] = [
        "Library/Keychains", ".ssh", ".gnupg",
        "Library/Application Support/com.apple.TCC",
        "Library/Mail", "Library/Messages", "Library/Photos",
    ]

    public let homeDirectory: URL
    private let homePath: String
    private let rootPaths: Set<String>
    private let subtreePaths: [String]
    private let userProtectedPaths: [String]
    private let orderlyDataPath: String

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        userProtectedPaths: [URL] = []
    ) {
        self.homeDirectory = homeDirectory
        let home = Self.canonicalPath(homeDirectory)
        self.homePath = home
        func inHome(_ relative: String) -> String {
            relative.isEmpty ? home : (home as NSString).appendingPathComponent(relative)
        }
        self.rootPaths = Set((Self.protectedSystemRoots.union(Self.protectedHomeRoots.map(inHome))).map(Self.comparisonKey))
        self.subtreePaths = Self.protectedSystemSubtrees + Self.protectedHomeSubtrees.map(inHome)
        self.userProtectedPaths = userProtectedPaths.map(Self.canonicalPath)
        self.orderlyDataPath = Self.canonicalPath(OrderlyPaths.supportDirectory(home: homeDirectory))
    }

    /// Verifica che il percorso si possa spostare, rinominare o cestinare.
    public func validate(_ url: URL) throws(Violation) {
        guard url.isFileURL else { throw .notAFileURL(url.absoluteString) }
        let raw = url.path(percentEncoded: false)
        guard !raw.isEmpty, !raw.contains("\0"), !raw.contains("\n"), !raw.contains("\r") else {
            throw .invalidPath(raw)
        }
        let path = Self.canonicalPath(url)

        if rootPaths.contains(Self.comparisonKey(path)) { throw .protectedLocation(path) }
        for area in subtreePaths where Self.path(path, isAtOrInside: area) {
            throw .insideProtectedArea(path: path, area: area)
        }
        if Self.isApplicationBundle(path), Self.path(path, isInside: "/System") {
            throw .systemApplication(path)
        }
        for protected in userProtectedPaths where Self.path(path, isAtOrInside: protected) {
            throw .userProtected(path)
        }
        if Self.path(path, isAtOrInside: orderlyDataPath) {
            throw .orderlyData(path)
        }
    }

    /// `true` se il percorso è consentito.
    public func isAllowed(_ url: URL) -> Bool {
        do { try validate(url); return true } catch { return false }
    }

    /// Verifica che un'app si possa disinstallare: mai le app Apple.
    public func validateApplication(at url: URL, bundleIdentifier: String?) throws(Violation) {
        let path = Self.canonicalPath(url)
        if let id = bundleIdentifier?.lowercased(), id.hasPrefix("com.apple.") {
            throw .systemApplication(path)
        }
        if Self.path(path, isInside: "/System") {
            throw .systemApplication(path)
        }
        try validate(url)
    }

    // MARK: - Normalizzazione

    /// Percorso assoluto, senza `.`/`..`, con i link simbolici della cartella genitore risolti
    /// (es. /var/folders → /private/var/folders). L'ultimo elemento NON viene risolto:
    /// cestinare un link simbolico non tocca la sua destinazione.
    public static func canonicalPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL.path(percentEncoded: false)
        var path = standardized.count > 1 && standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
        if path.isEmpty { path = "/" }
        if path == "/" { return "/" }
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let resolvedParent = resolveExistingPrefix(parent)
        return (resolvedParent as NSString).appendingPathComponent(name)
    }

    /// Risolve con realpath la parte più lunga del percorso che esiste davvero.
    private static func resolveExistingPrefix(_ path: String) -> String {
        var current = path
        var missing: [String] = []
        while true {
            if let resolved = realpath(current, nil) {
                defer { free(resolved) }
                var result = String(cString: resolved)
                for component in missing.reversed() {
                    result = (result as NSString).appendingPathComponent(component)
                }
                return result
            }
            if current == "/" || current.isEmpty { return path }
            missing.append((current as NSString).lastPathComponent)
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// APFS di norma non distingue maiuscole e minuscole: `~/library` è `~/Library`.
    /// I confronti ignorano quindi la differenza; su un volume che le distingue si blocca al più qualcosa in più.
    private static func comparisonKey(_ path: String) -> String {
        path.lowercased()
    }

    public static func path(_ path: String, isInside area: String) -> Bool {
        if area == "/" { return path != "/" }
        return comparisonKey(path).hasPrefix(comparisonKey(area) + "/")
    }

    /// `true` per l'area stessa e per tutto ciò che contiene.
    public static func path(_ path: String, isAtOrInside area: String) -> Bool {
        comparisonKey(path) == comparisonKey(area) || Self.path(path, isInside: area)
    }

    private static func isApplicationBundle(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".app")
    }
}
