import Foundation

/// Piccole utilità sul filesystem condivise dai moduli.
public enum FileSystem {
    /// `true` se il percorso esiste, senza seguire i link simbolici.
    public static func itemExists(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
    }

    public static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Spazio occupato su disco (allocato) da un file o da una cartella, in byte.
    public static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        func size(_ values: URLResourceValues?) -> Int64 {
            Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        let rootValues = try? url.resourceValues(forKeys: keys)
        guard rootValues?.isDirectory == true, rootValues?.isSymbolicLink != true else {
            return size(rootValues)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            total += size(try? child.resourceValues(forKeys: keys))
        }
        return total
    }

    /// Restituisce un URL libero accanto a quello richiesto: `nome (1).ext`, `nome (2).ext`...
    /// Non sovrascrive mai nulla.
    public static func availableURL(for url: URL, exists: (URL) -> Bool = FileSystem.itemExists(at:)) -> URL {
        guard exists(url) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        for index in 1...100_000 {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let candidate = directory.appending(path: name, directoryHint: .inferFromPath)
            if !exists(candidate) { return candidate }
        }
        return directory.appending(path: "\(base) \(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)"))
    }
}
