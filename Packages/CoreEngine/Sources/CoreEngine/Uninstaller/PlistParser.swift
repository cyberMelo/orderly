import Foundation

/// Legge le informazioni essenziali dall'Info.plist di un bundle .app.
public enum PlistParser {
    public static func dictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        else { return nil }
        return plist as? [String: Any]
    }

    /// `nil` se il bundle non ha un Info.plist leggibile con un CFBundleIdentifier.
    public static func app(at bundleURL: URL) -> InstalledApp? {
        let infoURL = bundleURL.appending(path: "Contents/Info.plist")
        guard let info = dictionary(at: infoURL),
              let identifier = (info["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespaces),
              !identifier.isEmpty
        else { return nil }
        let fileName = bundleURL.deletingPathExtension().lastPathComponent
        func string(_ key: String) -> String? {
            guard let value = (info[key] as? String)?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
            return value
        }
        return InstalledApp(
            url: bundleURL,
            bundleIdentifier: identifier,
            name: string("CFBundleName") ?? fileName,
            displayName: string("CFBundleDisplayName"),
            version: string("CFBundleShortVersionString") ?? string("CFBundleVersion"),
            executableName: string("CFBundleExecutable")
        )
    }
}
