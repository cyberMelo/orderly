import Foundation

/// Qualcosa che sa spostare un file nel Cestino e dire dove è finito.
/// Nei test si usa un cestino finto dentro una cartella temporanea.
public protocol Trashing: Sendable {
    /// Sposta l'elemento nel Cestino e restituisce il suo nuovo percorso.
    func trash(_ url: URL) throws -> URL
}

/// Cestino reale di macOS (`FileManager.trashItem`).
public struct TrashManager: Trashing {
    public enum TrashError: Error, LocalizedError {
        case missingResultingURL(String)

        public var errorDescription: String? {
            switch self {
            case .missingResultingURL(let p): "Il file \(p) è stato cestinato ma non so dove si trovi ora."
            }
        }
    }

    public init() {}

    public func trash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let trashed = resulting as URL? else {
            throw TrashError.missingResultingURL(url.path(percentEncoded: false))
        }
        return trashed
    }
}
