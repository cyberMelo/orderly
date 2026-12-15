import Foundation
import Testing
@testable import CoreEngine

/// Crea un finto bundle .app con Info.plist.
@discardableResult
func makeApp(in folder: URL, file: String, bundleID: String, name: String? = nil, version: String = "1.0", executable: String? = nil) throws -> URL {
    let app = folder.appending(path: "\(file).app", directoryHint: .isDirectory)
    let contents = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version]
    if let name { info["CFBundleName"] = name }
    if let executable { info["CFBundleExecutable"] = executable }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: app.appending(path: "Contents/Info.plist"))
    try Data(repeating: 1, count: 2048).write(to: contents.appending(path: executable ?? file))
    return app
}

@Suite("Disinstalla App")
struct UninstallerTests {
    // MARK: - AppScanner / PlistParser

    @Test("Trova le app, anche in una sottocartella, ed esclude quelle Apple")
    func scansApps() async throws {
        let sandbox = try Sandbox()
        let apps = sandbox.root.appending(path: "Applications", directoryHint: .isDirectory)
        try makeApp(in: apps, file: "Spotify", bundleID: "com.spotify.client", name: "Spotify", version: "1.2.3")
        try makeApp(in: apps.appending(path: "Utilities"), file: "Tool", bundleID: "com.example.tool")
        try makeApp(in: apps, file: "Pages", bundleID: "com.apple.iWork.Pages")
        try makeApp(in: apps.appending(path: "A/B"), file: "Deep", bundleID: "com.example.deep")
        try FileManager.default.createDirectory(at: apps.appending(path: "Broken.app/Contents"), withIntermediateDirectories: true)

        let found = await AppScanner(searchFolders: [apps]).scan()
        #expect(found.map(\.bundleIdentifier) == ["com.spotify.client", "com.example.tool"])
        let spotify = try #require(found.first)
        #expect(spotify.version == "1.2.3")
        #expect(spotify.title == "Spotify")
        #expect(spotify.sizeInBytes > 0)
    }

    // MARK: - LeftoverFinder

    func finderFixture() throws -> (Sandbox, InstalledApp, [LeftoverLocation]) {
        let sandbox = try Sandbox()
        let appURL = try makeApp(in: sandbox.root.appending(path: "Applications"), file: "Spotify", bundleID: "com.spotify.client", name: "Spotify")
        let app = try #require(PlistParser.app(at: appURL))
        let system = sandbox.root.appending(path: "SystemLibrary", directoryHint: .isDirectory)
        let locations = LeftoverLocation.defaults(home: sandbox.home, systemLibrary: system)
        for location in locations {
            try FileManager.default.createDirectory(at: location.url, withIntermediateDirectories: true)
        }
        return (sandbox, app, locations)
    }

    @Test("Trova i residui per Bundle ID e per nome esatto")
    func findsLeftovers() async throws {
        let (sandbox, app, locations) = try finderFixture()
        try sandbox.file("Library/Preferences/com.spotify.client.plist")
        try sandbox.file("Library/Caches/com.spotify.client/data")
        try sandbox.file("Library/Application Support/Spotify/prefs")
        try sandbox.file("Library/Saved Application State/com.spotify.client.savedState/window")
        try sandbox.file("Library/Group Containers/ABCDE12345.com.spotify.client/x")
        try sandbox.file("Library/Containers/com.spotify.client.helper/x")
        let systemLeftover = sandbox.root.appending(path: "SystemLibrary/LaunchDaemons/com.spotify.client.update.plist")
        try Data().write(to: systemLeftover)

        let found = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])
        let names = Set(found.map(\.url.lastPathComponent))
        #expect(names == [
            "com.spotify.client.plist", "com.spotify.client", "Spotify", "com.spotify.client.savedState",
            "ABCDE12345.com.spotify.client", "com.spotify.client.helper", "com.spotify.client.update.plist",
        ])
        let daemon = try #require(found.first { $0.url.lastPathComponent == "com.spotify.client.update.plist" })
        #expect(daemon.requiresAdmin)
        #expect(found.first { $0.url.lastPathComponent == "Spotify" }?.match == .appName)
    }

    @Test("Nessun falso positivo: niente sottostringhe, prefissi parziali o app Apple")
    func avoidsFalsePositives() async throws {
        let (sandbox, app, locations) = try finderFixture()
        try sandbox.file("Library/Preferences/com.spotify.clientx.plist")
        try sandbox.file("Library/Preferences/com.spotify.plist")
        try sandbox.file("Library/Application Support/SpotifyHelper/x")
        try sandbox.file("Library/Application Support/My Spotify Backups/x")
        try sandbox.file("Library/Caches/com.apple.Spotify/x")
        try sandbox.file("Library/Caches/spotify.com.client/x")

        let found = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])
        #expect(found.isEmpty, "Trovati: \(found.map(\.url.lastPathComponent))")
    }

    @Test("Non propone i file di un'altra app installata con Bundle ID più lungo")
    func keepsFilesOfSiblingApps() async throws {
        let (sandbox, app, locations) = try finderFixture()
        try sandbox.file("Library/Preferences/com.spotify.client.plist")
        try sandbox.file("Library/Caches/com.spotify.client.helper/x")
        try sandbox.file("Library/Preferences/com.spotify.client.beta.plist")
        try sandbox.file("Library/Caches/com.spotify.client.beta.helper/x")
        try sandbox.file("Library/Group Containers/ABCDE12345.com.spotify.client.beta/x")
        let beta = InstalledApp(url: URL(filePath: "/Applications/Spotify Beta.app"), bundleIdentifier: "com.spotify.client.beta", name: "Spotify Beta")

        let found = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app, beta])
        #expect(Set(found.map(\.url.lastPathComponent)) == ["com.spotify.client.plist", "com.spotify.client.helper"])
    }

    @Test("Nomi corti o generici non fanno match per nome")
    func ignoresShortAndGenericNames() throws {
        let notes = InstalledApp(url: URL(filePath: "/Applications/Notes.app"), bundleIdentifier: "com.example.notes", name: "Notes")
        let mail = InstalledApp(url: URL(filePath: "/Applications/Mail.app"), bundleIdentifier: "com.example.mailer", name: "Mail")
        let helper = InstalledApp(url: URL(filePath: "/Applications/Helper.app"), bundleIdentifier: "com.example.h", name: "Helper")
        #expect(LeftoverFinder.matchByName("Notes", isDirectory: true, app: notes) == nil)
        #expect(LeftoverFinder.matchByName("Mail", isDirectory: true, app: mail) == nil)
        #expect(LeftoverFinder.matchByName("Helper", isDirectory: true, app: helper) == nil)
        #expect(LeftoverFinder.matchByName("com.example.notes.plist", isDirectory: false, app: notes) == .bundleIdentifier)
    }

    @Test("Riconosce un LaunchAgent che avvia un eseguibile dentro l'app")
    func detectsLaunchAgentByTarget() async throws {
        let (sandbox, app, locations) = try finderFixture()
        let agent = sandbox.home.appending(path: "Library/LaunchAgents/com.vendor.updater.plist")
        let program = app.url.appending(path: "Contents/MacOS/Updater").path(percentEncoded: false)
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.vendor.updater", "ProgramArguments": [program, "--run"]], format: .xml, options: 0)
        try data.write(to: agent)
        let unrelated = sandbox.home.appending(path: "Library/LaunchAgents/com.other.agent.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Program": "/usr/local/bin/other"], format: .xml, options: 0).write(to: unrelated)

        let found = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])
        #expect(found.map(\.url.lastPathComponent) == ["com.vendor.updater.plist"])
        #expect(found.first?.match == .launchTarget)
    }

    @Test("Riconosce il servizio di sistema dichiarato con AssociatedBundleIdentifiers e il suo strumento con privilegi")
    func detectsAssociatedDaemonAndHelperTool() async throws {
        let (sandbox, app, locations) = try finderFixture()
        let system = sandbox.root.appending(path: "SystemLibrary")
        let helper = system.appending(path: "PrivilegedHelperTools/com.vendor.Helper")
        try Data(repeating: 2, count: 4096).write(to: helper)
        let daemon = system.appending(path: "LaunchDaemons/com.vendor.Helper.plist")
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.vendor.Helper",
            "Program": helper.path(percentEncoded: false),
            "AssociatedBundleIdentifiers": ["com.spotify.client"],
        ], format: .xml, options: 0).write(to: daemon)
        // Un altro demone dello stesso sviluppatore ma di un'altra app non va toccato.
        let otherHelper = system.appending(path: "PrivilegedHelperTools/com.vendor.Other")
        try Data().write(to: otherHelper)
        try PropertyListSerialization.data(fromPropertyList: [
            "Program": otherHelper.path(percentEncoded: false), "AssociatedBundleIdentifiers": ["com.vendor.other"],
        ], format: .xml, options: 0).write(to: system.appending(path: "LaunchDaemons/com.vendor.Other.plist"))

        // Un servizio condiviso con un'altra app non va proposto.
        try PropertyListSerialization.data(fromPropertyList: [
            "Program": "/Library/PrivilegedHelperTools/com.vendor.Shared",
            "AssociatedBundleIdentifiers": ["com.spotify.client", "com.vendor.other"],
        ], format: .xml, options: 0).write(to: system.appending(path: "LaunchDaemons/com.vendor.Shared.plist"))

        let found = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])
        #expect(Set(found.map(\.url.lastPathComponent)) == ["com.vendor.Helper.plist", "com.vendor.Helper"])
        #expect(found.allSatisfy { $0.requiresAdmin && $0.match == .launchTarget })
    }

    // MARK: - OrphanScanner

    @Test("Segnala gli orfani, rispettando app installate, whitelist e app note al sistema")
    func findsOrphans() throws {
        let sandbox = try Sandbox()
        try sandbox.file("Library/Preferences/com.gone.app.plist")
        try sandbox.file("Library/Caches/com.gone.app/x")
        try sandbox.file("Library/Preferences/com.spotify.client.plist")       // installata
        try sandbox.file("Library/Caches/com.spotify.client.helper/x")         // helper dell'installata
        try sandbox.file("Library/Preferences/com.spotify.old-player.plist")   // stesso sviluppatore
        try sandbox.file("Library/Preferences/com.apple.finder.plist")         // Apple
        try sandbox.file("Library/Caches/com.docker.docker/x")                 // whitelist
        try sandbox.file("Library/Application Support/Slack/x")                // non è un Bundle ID: ignorato
        try sandbox.file("Library/Preferences/org.elsewhere.app.plist")        // installata altrove

        let installed = [InstalledApp(url: URL(filePath: "/Applications/Spotify.app"), bundleIdentifier: "com.spotify.client", name: "Spotify")]
        let scanner = OrphanScanner(home: sandbox.home, isRegisteredWithSystem: { $0 == "org.elsewhere.app" })
        let groups = scanner.scan(installed: installed)

        #expect(Set(groups.map(\.bundleIdentifier)) == ["com.gone.app", "com.spotify.old-player"])
        let gone = try #require(groups.first { $0.bundleIdentifier == "com.gone.app" })
        #expect(gone.items.count == 2)
        #expect(gone.confidence == .high)
        #expect(groups.first { $0.bundleIdentifier == "com.spotify.old-player" }?.confidence == .medium)
    }

    @Test("Non segnala componenti interni di app installate, librerie comuni e dati condivisi")
    func ignoresEmbeddedAndSharedIdentifiers() throws {
        let sandbox = try Sandbox()
        let apps = sandbox.root.appending(path: "Applications", directoryHint: .isDirectory)
        let zoomURL = try makeApp(in: apps, file: "zoom.us", bundleID: "us.zoom.xos")
        try makeApp(in: zoomURL.appending(path: "Contents/Frameworks"), file: "ZoomClips", bundleID: "us.zoom.ZoomClips")
        try makeApp(in: zoomURL.appending(path: "Contents/Library/LaunchAgents"), file: "ZoomUpdater", bundleID: "us.zoom.updater")
        try makeApp(in: zoomURL.appending(path: "Contents/Frameworks"), file: "Short", bundleID: "com.gone")
        let wordURL = try makeApp(in: apps, file: "Word", bundleID: "com.microsoft.Word")

        try sandbox.file("Library/Preferences/us.zoom.ZoomClips.plist")        // componente interno
        try sandbox.file("Library/Preferences/us.zoom.updater.config.plist")   // dati del componente interno
        try sandbox.file("Library/Preferences/us.zoom.removed.plist")          // non più presente
        try sandbox.file("Library/Preferences/com.gone.app.plist")             // un ID di due parti non copre lo sviluppatore
        try sandbox.file("Library/Preferences/org.cups.PrintingPrefs.plist")   // macOS
        try sandbox.file("Library/Caches/org.freedesktop.thumbnails/x")        // condivisa
        try sandbox.file("Library/Caches/com.plausiblelabs.crashreporter.data/x")
        try sandbox.file("Library/Preferences/com.microsoft.office.plist")     // condiviso tra app Office

        let scanner = OrphanScanner(home: sandbox.home, isRegisteredWithSystem: { _ in false })
        let zoom = try #require(PlistParser.app(at: zoomURL))
        let word = try #require(PlistParser.app(at: wordURL))
        #expect(Set(scanner.scan(installed: [zoom, word]).map(\.bundleIdentifier)) == ["us.zoom.removed", "com.gone.app"])
        // Senza più app Microsoft, i dati condivisi diventano orfani.
        #expect(scanner.scan(installed: [zoom]).map(\.bundleIdentifier).contains("com.microsoft.office"))
    }

    @Test("Riconosce solo nomi in stile Bundle ID")
    func parsesBundleIdentifiers() {
        #expect(OrphanScanner.bundleIdentifier(fromName: "com.vendor.app.plist", isDirectory: false) == "com.vendor.app")
        #expect(OrphanScanner.bundleIdentifier(fromName: "com.vendor.App.savedState", isDirectory: true) == "com.vendor.app")
        #expect(OrphanScanner.bundleIdentifier(fromName: "Slack", isDirectory: true) == nil)
        #expect(OrphanScanner.bundleIdentifier(fromName: "com.vendor", isDirectory: true) == nil)
        #expect(OrphanScanner.bundleIdentifier(fromName: "1password.data.store", isDirectory: true) == nil)
        #expect(OrphanScanner.bundleIdentifier(fromName: "My Files.backup.zip", isDirectory: false) == nil)
    }

    // MARK: - UninstallPlanner

    @Test("Il piano include app e residui; le voci di sistema richiedono la password")
    func buildsPlan() async throws {
        let (sandbox, app, locations) = try finderFixture()
        try sandbox.file("Library/Preferences/com.spotify.client.plist")
        try Data().write(to: sandbox.root.appending(path: "SystemLibrary/LaunchDaemons/com.spotify.client.plist"))
        let leftovers = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])

        let plan = try UninstallPlanner(safetyGuard: sandbox.safetyGuard).plan(for: app, leftovers: leftovers)
        #expect(plan.module == .uninstaller)
        #expect(plan.items.count == 3)
        #expect(plan.items[0].source == app.url)
        #expect(plan.items[0].requiresAdmin == false)
        #expect(plan.items.filter(\.requiresAdmin).count == 1)
        #expect(plan.items.allSatisfy { $0.action == .trash })
    }

    @Test("Un'app non scrivibile (es. installata da un pacchetto come root) richiede la password")
    func readOnlyAppNeedsAdmin() throws {
        let (sandbox, app, _) = try finderFixture()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.url.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.url.path(percentEncoded: false)) }

        let plan = try UninstallPlanner(safetyGuard: sandbox.safetyGuard).plan(for: app, leftovers: [])
        #expect(plan.items.first?.requiresAdmin == true)
    }

    @Test("Rifiuta di pianificare la rimozione di un'app Apple")
    func refusesAppleApps() {
        let pages = InstalledApp(url: URL(filePath: "/Applications/Pages.app"), bundleIdentifier: "com.apple.iWork.Pages", name: "Pages")
        #expect(throws: UninstallPlanner.PlanError.self) {
            try UninstallPlanner().plan(for: pages, leftovers: [])
        }
    }

    @Test("Disinstallazione completa e ripristino dalla Cronologia")
    func uninstallAndUndo() async throws {
        let (sandbox, app, locations) = try finderFixture()
        let prefs = try sandbox.file("Library/Preferences/com.spotify.client.plist", contents: "prefs")
        let leftovers = await LeftoverFinder(locations: locations).leftovers(for: app, installed: [app])
        let plan = try UninstallPlanner(safetyGuard: sandbox.safetyGuard).plan(for: app, leftovers: leftovers)
        let (layer, _) = try sandbox.makeLayer()

        let result = try await layer.execute(plan)
        #expect(result.status == .completed)
        #expect(!FileSystem.itemExists(at: app.url))
        #expect(!FileSystem.itemExists(at: prefs))

        let undo = try await layer.undo(batchID: plan.id)
        #expect(undo.restored == 2)
        #expect(FileSystem.itemExists(at: app.url.appending(path: "Contents/Info.plist")))
        #expect(try sandbox.read(prefs) == "prefs")
    }
}
