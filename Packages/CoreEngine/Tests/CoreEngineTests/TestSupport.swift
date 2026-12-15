import Foundation
@testable import CoreEngine

/// Albero di cartelle temporaneo e fittizio, cancellato a fine test.
final class Sandbox {
    let root: URL
    let home: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "OrderlyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = root.appending(path: "home", directoryHint: .isDirectory)
        for folder in ["Downloads", "Documents", "Library/Caches", ".Trash"] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func file(_ relative: String, contents: String = "ciao") throws -> URL {
        let url = home.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func read(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    var safetyGuard: SafetyGuard { SafetyGuard(homeDirectory: home) }

    func makeLayer(privileged: any PrivilegedExecuting = FakePrivileged()) throws -> (SafetyLayer, AuditLogger) {
        let audit = try AuditLogger(databaseURL: root.appending(path: "audit/history.sqlite"))
        let layer = SafetyLayer(
            safetyGuard: safetyGuard,
            audit: audit,
            trasher: FakeTrash(directory: home.appending(path: ".Trash")),
            privileged: privileged,
            quarantineRoot: root.appending(path: "quarantine", directoryHint: .isDirectory)
        )
        return (layer, audit)
    }
}

/// Cestino finto: sposta nella cartella `.Trash` della home fittizia.
struct FakeTrash: Trashing {
    let directory: URL

    func trash(_ url: URL) throws -> URL {
        let destination = FileSystem.availableURL(for: directory.appending(path: url.lastPathComponent))
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

/// Esecutore "root" finto: applica i comandi con FileManager, senza password.
struct FakePrivileged: PrivilegedExecuting {
    var shouldCancel = false
    /// Simula un comando che si ferma dopo aver eseguito solo i primi N comandi.
    var failAfter: Int?

    func run(_ commands: [PrivilegedCommand], prompt: String) async throws {
        if shouldCancel { throw PrivilegedError.cancelledByUser }
        var commands = commands
        var failure: PrivilegedError?
        if let failAfter, failAfter < commands.count {
            commands = Array(commands.prefix(failAfter))
            failure = .failed("mv: rename failed: Permission denied")
        }
        // Verifica che i comandi siano sempre renderizzabili in modo sicuro.
        _ = try PrivilegedRunner.renderShellScript(commands)
        for command in commands {
            switch command {
            case .makeDirectory(let url):
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            case .move(let from, let to):
                guard !FileSystem.itemExists(at: to) else { throw PrivilegedError.failed("destinazione esistente") }
                try FileManager.default.moveItem(at: from, to: to)
            case .removeTree(let url):
                try FileManager.default.removeItem(at: url)
            case .deleteLocalSnapshot:
                break
            }
        }
        if let failure { throw failure }
    }
}
