import Foundation

/// Un'app trovata in /Applications o ~/Applications.
public struct InstalledApp: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let bundleIdentifier: String
    public let name: String
    public let displayName: String?
    public let version: String?
    public let executableName: String?
    public var lastUsedDate: Date?
    public var sizeInBytes: Int64

    public init(
        url: URL,
        bundleIdentifier: String,
        name: String,
        displayName: String? = nil,
        version: String? = nil,
        executableName: String? = nil,
        lastUsedDate: Date? = nil,
        sizeInBytes: Int64 = 0
    ) {
        self.url = url
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.displayName = displayName
        self.version = version
        self.executableName = executableName
        self.lastUsedDate = lastUsedDate
        self.sizeInBytes = sizeInBytes
    }

    /// Nome da mostrare all'utente.
    public var title: String { displayName ?? name }

    /// Nomi con cui l'app potrebbe aver chiamato le sue cartelle (match secondario, solo esatto).
    public var candidateNames: Set<String> {
        var names: Set<String> = [name, url.deletingPathExtension().lastPathComponent]
        if let displayName { names.insert(displayName) }
        if let executableName { names.insert(executableName) }
        return names
    }

    public var isAppleApp: Bool { bundleIdentifier.lowercased().hasPrefix("com.apple.") }
}
