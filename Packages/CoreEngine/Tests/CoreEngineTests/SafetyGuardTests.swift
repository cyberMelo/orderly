import Foundation
import Testing
@testable import CoreEngine

@Suite("SafetyGuard")
struct SafetyGuardTests {
    @Test("Rifiuta le cartelle di sistema", arguments: [
        "/", "/System", "/System/Library/CoreServices/Finder.app", "/usr", "/usr/bin/ls", "/bin", "/sbin/mount",
        "/private", "/private/etc/hosts", "/Library", "/Applications", "/var", "/tmp", "/etc/hosts",
        "/Library/Application Support", "/Library/LaunchDaemons", "/Users",
    ])
    func rejectsSystemPaths(path: String) {
        #expect(!SafetyGuard().isAllowed(URL(filePath: path)))
    }

    @Test("Rifiuta la home e le sue cartelle principali")
    func rejectsHomeRoots() throws {
        let sandbox = try Sandbox()
        let guardian = sandbox.safetyGuard
        for relative in ["", "Library", "Downloads", "Documents", "Library/Caches", "Library/Application Support", ".Trash"] {
            let url = relative.isEmpty ? sandbox.home : sandbox.home.appending(path: relative)
            #expect(!guardian.isAllowed(url), "\(relative) dovrebbe essere protetto")
        }
        #expect(!guardian.isAllowed(sandbox.home.appending(path: "Library/Keychains/login.keychain-db")))
        #expect(!guardian.isAllowed(sandbox.home.appending(path: ".ssh/id_ed25519")))
    }

    @Test("Consente i file normali dentro le cartelle utente")
    func allowsUserFiles() throws {
        let sandbox = try Sandbox()
        let file = try sandbox.file("Downloads/fattura.pdf")
        #expect(sandbox.safetyGuard.isAllowed(file))
        #expect(sandbox.safetyGuard.isAllowed(sandbox.home.appending(path: "Library/Caches/com.example.app")))
        #expect(sandbox.safetyGuard.isAllowed(URL(filePath: "/Library/Application Support/com.example.app")))
    }

    @Test("Non si aggira con .. o con i link simbolici di sistema")
    func normalizesTraversal() throws {
        let sandbox = try Sandbox()
        let sneaky = URL(filePath: sandbox.home.path(percentEncoded: false) + "/Downloads/../Library")
        #expect(!sandbox.safetyGuard.isAllowed(sneaky))
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/var/db/something")))
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/Users/../System/Library")))
    }

    @Test("Le aree protette sono protette anche in sé, non solo nel contenuto")
    func rejectsProtectedAreasThemselves() throws {
        let sandbox = try Sandbox()
        for relative in [".ssh", ".gnupg", "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Photos"] {
            #expect(!sandbox.safetyGuard.isAllowed(sandbox.home.appending(path: relative)), "\(relative) dovrebbe essere protetto")
        }
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/Library/Keychains")))
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/private/var/db")))
    }

    @Test("Non si aggira cambiando maiuscole e minuscole")
    func ignoresCase() throws {
        let sandbox = try Sandbox()
        for relative in ["downloads", "LIBRARY", "library/caches", ".SSH", "library/keychains/login.keychain-db"] {
            #expect(!sandbox.safetyGuard.isAllowed(sandbox.home.appending(path: relative)), "\(relative) dovrebbe essere protetto")
        }
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/SYSTEM")))
        #expect(!SafetyGuard().isAllowed(URL(filePath: "/library")))
        let guardian = SafetyGuard(homeDirectory: sandbox.home, userProtectedPaths: [sandbox.home.appending(path: "Documents/Importante")])
        #expect(!guardian.isAllowed(sandbox.home.appending(path: "Documents/importante")))
        #expect(!guardian.isAllowed(sandbox.home.appending(path: "Library/Application Support/orderly")))
    }

    @Test("Blocca le app Apple e quelle in /System")
    func rejectsAppleApps() {
        let guardian = SafetyGuard()
        #expect(throws: SafetyGuard.Violation.self) {
            try guardian.validateApplication(at: URL(filePath: "/Applications/Pages.app"), bundleIdentifier: "com.apple.iWork.Pages")
        }
        #expect(throws: SafetyGuard.Violation.self) {
            try guardian.validateApplication(at: URL(filePath: "/System/Applications/Notes.app"), bundleIdentifier: nil)
        }
        #expect(throws: Never.self) {
            try guardian.validateApplication(at: URL(filePath: "/Applications/Spotify.app"), bundleIdentifier: "com.spotify.client")
        }
    }

    @Test("Rispetta i percorsi protetti dall'utente e i dati di Orderly")
    func respectsUserAndInternalProtection() throws {
        let sandbox = try Sandbox()
        let keep = sandbox.home.appending(path: "Documents/Importante")
        let guardian = SafetyGuard(homeDirectory: sandbox.home, userProtectedPaths: [keep])
        #expect(!guardian.isAllowed(keep.appending(path: "contratto.pdf")))
        #expect(!guardian.isAllowed(OrderlyPaths.auditDatabase(home: sandbox.home)))
    }
}
