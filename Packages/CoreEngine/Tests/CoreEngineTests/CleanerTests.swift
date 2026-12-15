import Foundation
import Testing
@testable import CoreEngine

@Suite("Pulizia Disco")
struct CleanerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func age(_ url: URL, days: Double) throws {
        let date = now.addingTimeInterval(-days * 86_400)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    func scanner(_ sandbox: Sandbox, settings: CleanerSettings = CleanerSettings(), running: Set<String> = [], names: Set<String> = []) -> CleanerScanner {
        CleanerScanner(settings: settings, safetyGuard: sandbox.safetyGuard, runningApps: OpenAppsSnapshot(bundleIDs: running, names: names), now: now)
    }

    func result(_ results: [CleanerResult], _ id: String) -> CleanerResult? {
        results.first { $0.id == id }
    }

    @Test("Cache: prende le app, salta sistema, app aperte e app protette; la cartella resta")
    func caches() async throws {
        let sandbox = try Sandbox()
        try sandbox.file("Library/Caches/com.spotify.client/a", contents: String(repeating: "x", count: 5000))
        try sandbox.file("Library/Caches/com.apple.Safari/a")
        try sandbox.file("Library/Caches/com.running.app/a")
        try sandbox.file("Library/Caches/com.keep.me/a")
        try sandbox.file("Library/Caches/Homebrew/downloads/x.tar.gz")
        let settings = CleanerSettings(protectedBundleIDs: ["com.keep.me"])
        let results = await scanner(sandbox, settings: settings, running: ["com.running.app"])
            .scan(CleanerTarget.defaults(home: sandbox.home, settings: settings))
        let caches = try #require(result(results, "user-caches"))
        #expect(caches.items.map(\.url.lastPathComponent) == ["com.spotify.client"])
        #expect(caches.sizeInBytes > 0)
        // Homebrew compare solo tra gli strumenti sviluppatore.
        #expect(result(results, "package-caches")?.items.map(\.url.lastPathComponent) == ["Homebrew"])
    }

    @Test("App aperte riconosciute anche da produttore e nome, non solo dal Bundle ID")
    func runningAppsByFolderName() async throws {
        let sandbox = try Sandbox()
        try sandbox.file("Library/Caches/Google/Chrome/Default/a")
        try sandbox.file("Library/Caches/PassKit/a")
        try sandbox.file("Library/Caches/com.spotify.client/a")
        try sandbox.file("Library/Logs/Claude/main.log")
        try sandbox.file("Library/Logs/claude.log")
        try sandbox.file("Library/Logs/com.apple.AMPLibraryAgent/a")
        try sandbox.file("Library/Logs/zoom.us/a")

        let open = await scanner(sandbox, running: ["com.google.Chrome", "com.anthropic.claudefordesktop"], names: ["Claude"])
            .scan(CleanerTarget.defaults(home: sandbox.home))
        #expect(result(open, "user-caches")?.items.map(\.url.lastPathComponent) == ["com.spotify.client"])
        #expect(result(open, "user-logs")?.items.map(\.url.lastPathComponent) == ["zoom.us"])

        // Ad app chiuse le stesse cartelle tornano pulibili; quelle di sistema mai.
        let closed = await scanner(sandbox).scan(CleanerTarget.defaults(home: sandbox.home))
        #expect(Set(result(closed, "user-caches")?.items.map(\.url.lastPathComponent) ?? []) == ["Google", "com.spotify.client"])
        #expect(Set(result(closed, "user-logs")?.items.map(\.url.lastPathComponent) ?? []) == ["Claude", "claude.log", "zoom.us"])

        let helper = URL(filePath: "/Applications/OneDrive.app/Contents/OneDrive Sync Service.app")
        #expect(OpenAppsSnapshot.outermostAppName(helper) == "OneDrive")
    }

    @Test("Vecchi installer: solo estensioni giuste e più vecchi della soglia")
    func oldInstallers() async throws {
        let sandbox = try Sandbox()
        let old = try sandbox.file("Downloads/Vecchio.dmg")
        let recent = try sandbox.file("Downloads/Nuovo.pkg")
        let doc = try sandbox.file("Downloads/Fattura.pdf")
        let desktop = try sandbox.file("Desktop/Setup.iso")
        try age(old, days: 30); try age(recent, days: 2); try age(doc, days: 90); try age(desktop, days: 10)

        let results = await scanner(sandbox).scan(CleanerTarget.defaults(home: sandbox.home))
        let names = Set(result(results, "old-installers")?.items.map(\.url.lastPathComponent) ?? [])
        #expect(names == ["Vecchio.dmg"])
        // Le immagini .iso stanno in una voce a parte, mai preselezionata.
        #expect(result(results, "disk-images")?.items.map(\.url.lastPathComponent) == ["Setup.iso"])
        #expect(!CleanerPlanner.recommended(results).contains("disk-images"))
    }

    @Test("Soglia d'età globale e percorsi protetti")
    func ageAndProtectedPaths() async throws {
        let sandbox = try Sandbox()
        let fresh = try sandbox.file("Library/Logs/fresh.log")
        let stale = try sandbox.file("Library/Logs/stale.log")
        let kept = try sandbox.file("Library/Logs/Importante/x.log")
        try age(fresh, days: 1); try age(stale, days: 40); try age(kept.deletingLastPathComponent(), days: 40)
        let settings = CleanerSettings(protectedPaths: [kept.deletingLastPathComponent().path(percentEncoded: false)], minimumAgeDays: 7)

        let results = await scanner(sandbox, settings: settings).scan(CleanerTarget.defaults(home: sandbox.home, settings: settings))
        #expect(result(results, "user-logs")?.items.map(\.url.lastPathComponent) == ["stale.log"])
    }

    @Test("File di build: solo con il file di progetto accanto e in progetti fermi")
    func staleArtifacts() async throws {
        let sandbox = try Sandbox()
        let projects = "Developer"
        // Progetto fermo con node_modules.
        let oldPkg = try sandbox.file("\(projects)/vecchio/package.json")
        let oldModules = try sandbox.file("\(projects)/vecchio/node_modules/lib/index.js")
        // Progetto attivo.
        try sandbox.file("\(projects)/attivo/package.json")
        try sandbox.file("\(projects)/attivo/node_modules/lib/index.js")
        // Cartella "build" senza file di progetto: non è un artefatto.
        let notArtifact = try sandbox.file("\(projects)/foto/build/foto.jpg")
        // Rust fermo, annidato.
        let cargo = try sandbox.file("\(projects)/gruppo/rusty/Cargo.toml")
        let target = try sandbox.file("\(projects)/gruppo/rusty/target/debug/bin")
        for url in [oldPkg, oldModules, oldModules.deletingLastPathComponent(), notArtifact, cargo, target] { try age(url, days: 200) }
        try age(sandbox.home.appending(path: "\(projects)/foto"), days: 200)

        let settings = CleanerSettings(projectsFolder: sandbox.home.appending(path: projects).path(percentEncoded: false), staleProjectDays: 60)
        let results = await scanner(sandbox, settings: settings).scan(CleanerTarget.defaults(home: sandbox.home, settings: settings))
        let found = Set(result(results, "stale-build-artifacts")?.items.map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.url.lastPathComponent } ?? [])
        #expect(found == ["vecchio/node_modules", "rusty/target"])
    }

    @Test("Seleziona solo consigliati: sicure e non manuali")
    func recommendedSelection() async throws {
        let sandbox = try Sandbox()
        try sandbox.file("Library/Caches/com.spotify.client/a", contents: "abc")
        try sandbox.file("Library/Developer/Xcode/DerivedData/App-abc/x", contents: "abc")
        try sandbox.file("Library/Application Support/MobileSync/Backup/0000-1111/Info.plist", contents: "abc")
        let results = await scanner(sandbox).scan(CleanerTarget.defaults(home: sandbox.home))
        #expect(CleanerPlanner.recommended(results) == ["user-caches"])
    }

    @Test("Il piano manda tutto nel Cestino e si annulla")
    func planExecuteUndo() async throws {
        let sandbox = try Sandbox()
        let cache = try sandbox.file("Library/Caches/com.spotify.client/a", contents: "cache")
        let log = try sandbox.file("Library/Logs/app.log", contents: "log")
        let results = await scanner(sandbox).scan(CleanerTarget.defaults(home: sandbox.home))
        let chosen = results.filter { ["user-caches", "user-logs"].contains($0.id) }
        let plan = CleanerPlanner.plan(chosen)
        #expect(plan.module == .cleaner)
        #expect(plan.items.count == 2)
        #expect(plan.items.allSatisfy { $0.action == .trash && !$0.requiresAdmin })

        let (layer, _) = try sandbox.makeLayer()
        let executed = try await layer.execute(plan)
        #expect(executed.status == .completed)
        #expect(!FileSystem.itemExists(at: cache))
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Library/Caches")))
        _ = try await layer.undo(batchID: plan.id)
        #expect(try sandbox.read(cache) == "cache")
        #expect(try sandbox.read(log) == "log")
    }

    @Test("Impostazioni salvate e rilette in JSON")
    func settingsRoundTrip() throws {
        let sandbox = try Sandbox()
        let settings = CleanerSettings(protectedPaths: ["~/Documents/Tieni"], protectedBundleIDs: ["com.x.y"], minimumAgeDays: 3, projectsFolder: "~/Developer")
        try settings.save(home: sandbox.home)
        #expect(CleanerSettings.load(home: sandbox.home) == settings)
    }

    @Test("Snapshot: lettura dell'output di tmutil e token validi")
    func snapshots() throws {
        let output = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-14-093012.local
        com.apple.TimeMachine.2026-12-15-101010.local
        com.apple.os.update-ABC
        """
        let parsed = APFSSnapshotManager.parse(output)
        #expect(parsed.map(\.dateToken) == ["2026-12-14-093012", "2026-12-15-101010"])
        #expect(parsed.first?.date != nil)
        #expect(!APFSSnapshotManager.isValidToken("2026-12-15-101010; rm -rf /"))
        #expect(throws: PrivilegedError.self) {
            try PrivilegedRunner.renderShellScript([.deleteLocalSnapshot("x'; reboot")])
        }
        #expect(try PrivilegedRunner.renderShellScript([.deleteLocalSnapshot("2026-12-15-101010")])
                == "/usr/bin/tmutil deletelocalsnapshots '2026-12-15-101010'")
    }
}
