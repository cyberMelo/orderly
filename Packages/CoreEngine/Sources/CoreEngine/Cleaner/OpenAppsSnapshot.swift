import AppKit

/// App aperte in questo momento: servono alla Pulizia Disco per non toccarne cache e log.
public struct OpenAppsSnapshot: Sendable, Equatable {
    public let bundleIDs: Set<String>
    /// Nome mostrato e nome del pacchetto .app: molte app chiamano così le proprie cartelle (es. `Logs/Claude`).
    public let names: Set<String>

    public init(bundleIDs: Set<String> = [], names: Set<String> = []) {
        self.bundleIDs = bundleIDs
        self.names = names
    }

    public static func current() -> OpenAppsSnapshot {
        let apps = NSWorkspace.shared.runningApplications
        return OpenAppsSnapshot(
            bundleIDs: Set(apps.compactMap(\.bundleIdentifier)),
            names: Set(apps.compactMap(\.localizedName) + apps.compactMap { $0.bundleURL.flatMap(outermostAppName) })
        )
    }

    /// `/Applications/OneDrive.app/Contents/…/Helper.app` → `OneDrive`.
    static func outermostAppName(_ url: URL) -> String? {
        url.pathComponents.first { $0.lowercased().hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }
}
