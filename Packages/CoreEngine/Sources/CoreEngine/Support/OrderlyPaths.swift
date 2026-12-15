import Foundation

/// Percorsi interni di Orderly. L'app non è in sandbox, quindi
/// Application Support è quello reale dell'utente.
public enum OrderlyPaths {
    public static func supportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/Application Support/Orderly", directoryHint: .isDirectory)
    }

    public static func auditDatabase(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appending(path: "history.sqlite", directoryHint: .notDirectory)
    }

    /// Cartella dove finiscono i file di sistema (in /Library) rimossi con la password:
    /// il Cestino normale non li può contenere in modo ripristinabile.
    public static func quarantineDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appending(path: "Quarantine", directoryHint: .isDirectory)
    }
}
