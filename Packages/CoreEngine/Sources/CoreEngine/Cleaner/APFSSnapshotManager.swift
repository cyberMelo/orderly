import Foundation

/// Snapshot locali di Time Machine (APFS).
public struct LocalSnapshot: Sendable, Identifiable, Hashable {
    public var id: String { name }
    /// Es. `com.apple.TimeMachine.2026-12-15-101010.local`.
    public let name: String
    /// Es. `2026-12-15-101010`: è ciò che si passa a `tmutil deletelocalsnapshots`.
    public let dateToken: String
    public let date: Date?
}

public enum APFSSnapshotManager {
    /// `YYYY-MM-DD-HHMMSS`, unico formato accettato per l'eliminazione.
    public static func isValidToken(_ token: String) -> Bool {
        let parts = token.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let lengths = [4, 2, 2, 6]
        return zip(parts, lengths).allSatisfy { part, length in
            part.count == length && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    public static func list() throws -> [LocalSnapshot] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", "/"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ output: String) -> [LocalSnapshot] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            guard name.hasPrefix("com.apple.TimeMachine."), name.hasSuffix(".local") else { return nil }
            let token = String(name.dropFirst("com.apple.TimeMachine.".count).dropLast(".local".count))
            guard isValidToken(token) else { return nil }
            return LocalSnapshot(name: name, dateToken: token, date: formatter.date(from: token))
        }
        .sorted { $0.dateToken < $1.dateToken }
    }
}
