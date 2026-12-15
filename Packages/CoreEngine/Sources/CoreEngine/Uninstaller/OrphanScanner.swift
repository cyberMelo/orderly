import AppKit
import Foundation

/// Residui di un'app che non risulta più installata.
public struct OrphanGroup: Sendable, Identifiable, Hashable {
    public enum Confidence: String, Sendable {
        /// Nessuna app dello stesso sviluppatore è installata.
        case high
        /// Lo sviluppatore ha altre app installate: controllare prima.
        case medium
    }

    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let items: [Leftover]
    public let confidence: Confidence

    public var sizeInBytes: Int64 { items.reduce(0) { $0 + $1.sizeInBytes } }
    public var lastModified: Date? {
        items.compactMap { try? $0.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }
}

/// Cerca cartelle e preferenze con un Bundle ID che non corrisponde a nessuna app installata.
/// I risultati non vanno mai preselezionati: sono suggerimenti da controllare.
public struct OrphanScanner: Sendable {
    /// Prefissi mai considerati orfani: sistema e strumenti da riga di comando o runtime comuni.
    public static let defaultWhitelist: [String] = [
        "com.apple.", "group.com.apple.", "homebrew", "sh.brew", "com.docker.", "org.git", "com.github.",
        "com.openssh", "org.python", "org.nodejs", "org.npmjs", "com.microsoft.vscode.", "org.mozilla.",
        "com.google.keystone", "com.google.softwareupdate", "org.swift", "com.jetbrains.toolbox",
        "com.oracle.java", "net.java.", "org.ruby-lang", "org.rust-lang", "com.vmware.fusion.",
        // Stampa di macOS e miniature condivise tra più app.
        "org.cups.", "org.freedesktop.",
        // Librerie incluse in molte app: il nome non dice a quale app appartengono i dati.
        "org.sparkle-project.", "com.plausiblelabs.crashreporter", "com.onevcat.kingfisher", "com.segment.storage",
    ]

    /// Dati comuni a più app dello stesso sviluppatore: non sono orfani finché ne resta installata una.
    static let sharedByVendor: Set<String> = ["com.microsoft.office", "com.microsoft.shared"]

    public let locations: [LeftoverLocation]
    public let whitelist: [String]
    /// Dice se un Bundle ID corrisponde comunque a un'app presente sul Mac (anche fuori da /Applications).
    public let isRegisteredWithSystem: @Sendable (String) -> Bool

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        locations: [LeftoverLocation]? = nil,
        whitelist: [String] = OrphanScanner.defaultWhitelist,
        isRegisteredWithSystem: @escaping @Sendable (String) -> Bool = OrphanScanner.launchServicesKnows
    ) {
        self.locations = locations ?? [
            LeftoverLocation(url: home.appending(path: "Library/Application Support"), label: "Dati dell'app", requiresAdmin: false),
            LeftoverLocation(url: home.appending(path: "Library/Caches"), label: "Cache", requiresAdmin: false),
            LeftoverLocation(url: home.appending(path: "Library/Preferences"), label: "Preferenze", requiresAdmin: false),
        ]
        self.whitelist = whitelist.map { $0.lowercased() }
        self.isRegisteredWithSystem = isRegisteredWithSystem
    }

    public static let launchServicesKnows: @Sendable (String) -> Bool = { bundleID in
        !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public func scan(installed: [InstalledApp]) -> [OrphanGroup] {
        let installedIDs = installed.map { $0.bundleIdentifier.lowercased() }
        let installedVendors = Set(installedIDs.compactMap(Self.vendor))
        // Componenti interni alle app installate. Servono almeno tre parti, per non coprire un intero sviluppatore.
        let embeddedIDs = installed
            .reduce(into: Set<String>()) { $0.formUnion(AppScanner.embeddedBundleIdentifiers(in: $1.url)) }
            .filter { $0.split(separator: ".").count >= 3 }
        var grouped: [String: [Leftover]] = [:]
        var registeredCache: [String: Bool] = [:]

        for location in locations {
            guard let children = try? FileManager.default.contentsOfDirectory(at: location.url, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                guard let bundleID = Self.bundleIdentifier(fromName: child.lastPathComponent, isDirectory: FileSystem.isDirectory(child)) else { continue }
                if whitelist.contains(where: { bundleID.hasPrefix($0) }) { continue }
                // Appartiene a un'app installata (anche come helper o estensione)?
                if installedIDs.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") || $0.hasPrefix(bundleID + ".") }) { continue }
                if embeddedIDs.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") }) { continue }
                if Self.sharedByVendor.contains(bundleID), Self.vendor(bundleID).map(installedVendors.contains) == true { continue }
                let registered = registeredCache[bundleID] ?? isRegisteredWithSystem(bundleID)
                registeredCache[bundleID] = registered
                if registered { continue }
                grouped[bundleID, default: []].append(
                    Leftover(url: child, location: location, match: .bundleIdentifier, sizeInBytes: FileSystem.allocatedSize(of: child))
                )
            }
        }

        return grouped.map { bundleID, items in
            let vendor = Self.vendor(bundleID)
            let confidence: OrphanGroup.Confidence = vendor.map(installedVendors.contains) == true ? .medium : .high
            return OrphanGroup(bundleIdentifier: bundleID, items: items.sorted { $0.url.path() < $1.url.path() }, confidence: confidence)
        }
        .sorted { $0.sizeInBytes > $1.sizeInBytes }
    }

    /// Solo nomi in stile Bundle ID (almeno tre parti, es. `com.vendor.app`); il resto si ignora.
    static func bundleIdentifier(fromName rawName: String, isDirectory: Bool) -> String? {
        var name = rawName.lowercased()
        if !isDirectory, name.hasSuffix(".plist") { name = String(name.dropLast(6)) }
        if name.hasSuffix(".savedstate") { name = String(name.dropLast(11)) }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        // Il primo pezzo deve sembrare un dominio rovesciato (com, org, io, net, de, it...).
        guard let first = parts.first, first.count >= 2, first.count <= 6, first.allSatisfy(\.isLetter) else { return nil }
        return name
    }

    static func vendor(_ bundleID: String) -> String? {
        let parts = bundleID.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return nil }
        return parts.prefix(2).joined(separator: ".")
    }
}
