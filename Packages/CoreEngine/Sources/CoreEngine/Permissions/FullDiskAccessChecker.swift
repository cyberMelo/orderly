import Foundation

public enum FullDiskAccessStatus: String, Sendable {
    case granted
    case denied
    case unknown
}

/// Controlla se Orderly ha l'Accesso completo al disco provando a leggere file protetti dalla privacy di macOS.
public struct FullDiskAccessChecker: Sendable {
    /// Apre Impostazioni di Sistema › Privacy e sicurezza › Accesso completo al disco.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static let probes = [
        "Library/Application Support/com.apple.TCC/TCC.db",
        "Library/Safari/Bookmarks.plist",
        "Library/Safari/History.db",
        "Library/Mail",
    ]

    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public func check() -> FullDiskAccessStatus {
        for relative in Self.probes {
            let path = homeDirectory.appending(path: relative).path(percentEncoded: false)
            let fd = open(path, O_RDONLY | O_NONBLOCK)
            if fd >= 0 {
                close(fd)
                Log.permissions.debug("Accesso completo al disco: concesso (\(relative, privacy: .public))")
                return .granted
            }
            switch errno {
            case EPERM, EACCES:
                Log.permissions.info("Accesso completo al disco: non concesso")
                return .denied
            default:
                continue // il file di prova non esiste: provo il successivo
            }
        }
        return .unknown
    }
}
