import CoreServices
import Foundation
import UniformTypeIdentifiers

/// Le informazioni su un file che servono alle regole.
public struct FileFacts: Sendable, Equatable, Identifiable {
    public var id: URL { url }
    public let url: URL
    public let sizeInBytes: Int64
    public let created: Date?
    public let modified: Date?
    public let accessed: Date?
    public let added: Date?
    /// Ultima apertura secondo Spotlight (`kMDItemLastUsedDate`), se nota.
    public let lastOpened: Date?
    /// macOS marca gli screenshot con l'attributo `kMDItemIsScreenCapture`.
    public let isScreenCapture: Bool

    public init(url: URL, sizeInBytes: Int64 = 0, created: Date? = nil, modified: Date? = nil,
                accessed: Date? = nil, added: Date? = nil, lastOpened: Date? = nil, isScreenCapture: Bool = false) {
        self.url = url
        self.sizeInBytes = sizeInBytes
        self.created = created
        self.modified = modified
        self.accessed = accessed
        self.added = added
        self.lastOpened = lastOpened
        self.isScreenCapture = isScreenCapture
    }

    public var name: String { url.lastPathComponent }

    public func date(_ attribute: FileDateAttribute) -> Date? {
        switch attribute {
        case .created: created ?? modified
        case .modified: modified
        case .accessed: accessed ?? modified
        case .added: added ?? created ?? modified
        // Il più recente tra apertura, arrivo e modifica: un file scaricato ieri e mai aperto non è "vecchio".
        case .lastUsed: [lastOpened, added, modified].compactMap { $0 }.max() ?? created
        }
    }

    /// Data usata nei segnaposto `{year}`, `{month}`...: quando il file è arrivato o è stato creato.
    public var referenceDate: Date? { added ?? created ?? modified }

    /// Legge le informazioni dal disco. `nil` se il file non esiste o non è un file normale.
    public static func read(_ url: URL) -> FileFacts? {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey,
            .contentModificationDateKey, .contentAccessDateKey, .addedToDirectoryDateKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
        return FileFacts(
            url: url,
            sizeInBytes: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0),
            created: values.creationDate,
            modified: values.contentModificationDate,
            accessed: values.contentAccessDate,
            added: values.addedToDirectoryDate,
            lastOpened: lastOpenedDate(url),
            isScreenCapture: hasScreenCaptureFlag(url)
        )
    }

    /// Data di ultima apertura da Spotlight; `nil` se Spotlight non la conosce.
    static func lastOpenedDate(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static func hasScreenCaptureFlag(_ url: URL) -> Bool {
        let name = "com.apple.metadata:kMDItemIsScreenCapture"
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) > 0
        }
    }
}

/// Riconosce estensioni multiple e famiglie di file.
public enum FileClassifier {
    /// Estensioni composte che contano come una sola.
    static let compoundExtensions = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    /// Estensione in minuscolo, considerando quelle composte (`archivio.tar.gz` → `tar.gz`).
    public static func fullExtension(of name: String) -> String {
        let lowered = name.lowercased()
        if let compound = compoundExtensions.first(where: { lowered.hasSuffix("." + $0) }) {
            return compound
        }
        return (lowered as NSString).pathExtension
    }

    /// Nome senza estensione (anche composta).
    public static func baseName(of name: String) -> String {
        let ext = fullExtension(of: name)
        guard !ext.isEmpty, name.count > ext.count + 1 else { return name }
        return String(name.dropLast(ext.count + 1))
    }

    static let archiveExtensions: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "tar.gz", "tar.bz2", "tar.xz", "tar.zst"]
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso"]
    static let documentExtensions: Set<String> = ["doc", "docx", "pages", "odt", "rtf", "txt", "md"]
    static let spreadsheetExtensions: Set<String> = ["xls", "xlsx", "numbers", "ods", "csv"]
    static let presentationExtensions: Set<String> = ["ppt", "pptx", "key", "odp"]
    static let screenshotPrefixes = ["screenshot", "istantanea", "schermata", "screen shot", "cattura"]

    public static func matches(_ facts: FileFacts, kind: FileKind) -> Bool {
        let ext = fullExtension(of: facts.name)
        let type = UTType(filenameExtension: ext)
        func conforms(_ other: UTType) -> Bool { type?.conforms(to: other) ?? false }
        switch kind {
        case .image:
            return conforms(.image)
        case .screenshot:
            guard conforms(.image) else { return false }
            if facts.isScreenCapture { return true }
            let lowered = facts.name.lowercased()
            return screenshotPrefixes.contains { lowered.hasPrefix($0) }
        case .pdf:
            return ext == "pdf"
        case .document:
            return documentExtensions.contains(ext)
        case .spreadsheet:
            return spreadsheetExtensions.contains(ext)
        case .presentation:
            return presentationExtensions.contains(ext)
        case .archive:
            return archiveExtensions.contains(ext)
        case .installer:
            return installerExtensions.contains(ext)
        case .video:
            return conforms(.movie) || conforms(.video)
        case .audio:
            return conforms(.audio)
        }
    }

    /// La prima famiglia che corrisponde (per `{kind}`).
    public static func kind(of facts: FileFacts) -> FileKind? {
        let order: [FileKind] = [.screenshot, .pdf, .image, .video, .audio, .archive, .installer, .spreadsheet, .presentation, .document]
        return order.first { matches(facts, kind: $0) }
    }
}
