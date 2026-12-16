import Foundation
import Synchronization
import Testing
@testable import CoreEngine

@Suite("Monitoraggio: watcher e ordine automatico")
struct WatcherTests {
    @Test("Le regole automatiche escludono Cestino, regole non preselezionate e cartelle non osservate")
    func automaticRules() {
        let auto = AutoOrganizer.automaticRules(RuleSet.presets)
        let names = auto.rules.map(\.name)
        #expect(!names.contains("File vecchi"))
        #expect(!names.contains("Vecchi installer"))
        #expect(names.contains("Fatture PDF"))
        #expect(names.contains("Archivi compressi"))
        #expect(auto.rules.allSatisfy { $0.sourceFolders == ["~/Downloads"] })
    }

    @Test("Piano automatico: sposta le fatture di Download, non tocca la Scrivania")
    func automaticPlan() async throws {
        let sandbox = try Sandbox()
        let invoice = try sandbox.file("Downloads/fattura-gas.pdf", contents: "f")
        try sandbox.file("Desktop/fattura-acqua.pdf", contents: "f")
        let old = Date.now.addingTimeInterval(-3600)
        for path in ["Downloads/fattura-gas.pdf", "Desktop/fattura-acqua.pdf"] {
            try FileManager.default.setAttributes([.modificationDate: old],
                                                  ofItemAtPath: sandbox.home.appending(path: path).path(percentEncoded: false))
        }
        let rules = AutoOrganizer.automaticRules(RuleSet.presets)
        let scanner = OrganizerScanner(engine: RuleEngine(home: sandbox.home), safetyGuard: sandbox.safetyGuard)
        let preview = await scanner.preview(rules)
        let plan = try #require(AutoOrganizer.plan(preview, rules: rules))
        #expect(plan.items.map(\.source) == [invoice])
        #expect(plan.items.allSatisfy { $0.action != .trash })
    }

    @Test("FolderWatcher avvisa dopo un nuovo file, una volta sola per una raffica di eventi")
    func folderWatcher() async throws {
        let sandbox = try Sandbox()
        let folder = sandbox.home.appending(path: "Downloads")
        let count = Mutex(0)
        let watcher = FolderWatcher(url: folder, debounce: 0.3) { count.withLock { $0 += 1 } }
        #expect(watcher.start())
        for i in 0..<5 { try sandbox.file("Downloads/f\(i).txt") }
        for _ in 0..<40 where count.withLock({ $0 }) == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(count.withLock { $0 } == 1)
        watcher.stop()
        #expect(!watcher.isRunning)
    }

    @Test("App nel Cestino: trova solo quelle arrivate dopo la data indicata")
    func trashedApps() throws {
        let sandbox = try Sandbox()
        let app = sandbox.home.appending(path: ".Trash/Prova.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.esempio.prova", "CFBundleName": "Prova", "CFBundleExecutable": "Prova"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appending(path: "Info.plist"))
        let detector = TrashedAppDetector(trash: sandbox.home.appending(path: ".Trash"))
        #expect(detector.apps(addedSince: .distantPast).map(\.bundleIdentifier) == ["com.esempio.prova"])
        #expect(detector.apps(addedSince: .now.addingTimeInterval(60)).isEmpty)
    }
}
