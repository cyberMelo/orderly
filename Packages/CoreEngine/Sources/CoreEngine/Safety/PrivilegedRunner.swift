import Foundation

/// Operazioni eseguibili come amministratore. Volutamente poche e senza shell libera.
public enum PrivilegedCommand: Sendable, Equatable {
    case makeDirectory(URL)
    /// Sposta senza mai sovrascrivere (`mv -n`).
    case move(from: URL, to: URL)
    /// Elimina definitivamente una cartella. Il SafetyLayer la usa solo dentro la quarantena di Orderly.
    case removeTree(URL)
    /// Elimina uno snapshot locale di Time Machine (token `YYYY-MM-DD-HHMMSS`).
    case deleteLocalSnapshot(String)
}

public enum PrivilegedError: Error, Equatable, Sendable, LocalizedError {
    case invalidPath(String)
    case cancelledByUser
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let p): "Percorso non ammesso per un'operazione con password: \(p)"
        case .cancelledByUser: "Operazione annullata: password non inserita."
        case .failed(let message): "L'operazione con password non è riuscita: \(message)"
        }
    }
}

/// Esegue comandi con privilegi di amministratore. Nei test si usa un'implementazione finta.
public protocol PrivilegedExecuting: Sendable {
    func run(_ commands: [PrivilegedCommand], prompt: String) async throws
}

/// Root su richiesta tramite `osascript … with administrator privileges`.
/// Niente XPC helper: un solo dialogo password per ogni gruppo di operazioni.
public struct PrivilegedRunner: PrivilegedExecuting {
    public init() {}

    public func run(_ commands: [PrivilegedCommand], prompt: String) async throws {
        guard !commands.isEmpty else { return }
        let shell = try Self.renderShellScript(commands)
        let script = Self.renderAppleScript(shellScript: shell, prompt: prompt)
        Log.privileged.info("Esecuzione di \(commands.count) operazioni con privilegi di amministratore")
        try await Task.detached(priority: .userInitiated) {
            try Self.runOsascript(script)
        }.value
    }

    // MARK: - Rendering (testato a parte)

    /// Mette una stringa tra apici singoli per la shell, neutralizzando ogni carattere speciale.
    public static func shellQuote(_ value: String) throws(PrivilegedError) -> String {
        guard !value.isEmpty,
              !value.contains("\0"), !value.contains("\n"), !value.contains("\r")
        else { throw .invalidPath(value) }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func quotedPath(_ url: URL) throws(PrivilegedError) -> String {
        guard url.isFileURL else { throw .invalidPath(url.absoluteString) }
        let path = url.standardizedFileURL.path(percentEncoded: false)
        guard path.hasPrefix("/") else { throw .invalidPath(path) }
        return try shellQuote(path)
    }

    public static func renderShellScript(_ commands: [PrivilegedCommand]) throws(PrivilegedError) -> String {
        var lines: [String] = []
        for command in commands {
            switch command {
            case .makeDirectory(let url):
                lines.append("/bin/mkdir -p -- \(try quotedPath(url))")
            case .move(let from, let to):
                let source = try quotedPath(from)
                let destination = try quotedPath(to)
                // `test ! -e` + `mv -n`: se la destinazione esiste ci si ferma con errore.
                lines.append("/bin/test ! -e \(destination) && /bin/mv -n -- \(source) \(destination)")
            case .removeTree(let url):
                lines.append("/bin/rm -rf -- \(try quotedPath(url))")
            case .deleteLocalSnapshot(let token):
                guard APFSSnapshotManager.isValidToken(token) else { throw .invalidPath(token) }
                lines.append("/usr/bin/tmutil deletelocalsnapshots \(try shellQuote(token))")
            }
        }
        return lines.joined(separator: " && ")
    }

    /// Escape per una stringa AppleScript tra doppi apici.
    public static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    public static func renderAppleScript(shellScript: String, prompt: String) -> String {
        "do shell script \"\(appleScriptEscape(shellScript))\" with prompt \"\(appleScriptEscape(prompt))\" with administrator privileges"
    }

    private static func runOsascript(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("-128") { throw PrivilegedError.cancelledByUser }
            Log.privileged.error("osascript fallito: \(message, privacy: .public)")
            throw PrivilegedError.failed(message)
        }
    }
}
