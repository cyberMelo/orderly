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
        #expect(plan.items.map { SafetyGuard.canonicalPath($0.source) } == [SafetyGuard.canonicalPath(invoice)])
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

    @Test("Piano automatico: solo file nuovi, mai quelli esclusi (es. ripristinati dalla Cronologia)")
    func automaticPlanFilters() throws {
        let rules = AutoOrganizer.automaticRules(RuleSet.presets)
        let ruleID = try #require(rules.rules.first { $0.name == "Archivi compressi" }).id
        let start = Date.now
        func proposal(_ name: String, added: Date) -> OrganizerProposal {
            let url = URL(filePath: "/u/Downloads/\(name)")
            return OrganizerProposal(file: FileFacts(url: url, added: added), ruleIDs: [ruleID], ruleNames: ["Archivi compressi"],
                                     outcome: .move(to: URL(filePath: "/u/Downloads/Archivi/\(name)")))
        }
        let preview = OrganizerPreview(proposals: [
            proposal("vecchio.zip", added: start.addingTimeInterval(-60)),
            proposal("nuovo.zip", added: start.addingTimeInterval(5)),
            proposal("ripristinato.zip", added: start.addingTimeInterval(5)),
        ])
        let plan = try #require(AutoOrganizer.plan(preview, rules: rules, onlyAddedAfter: start,
                                                   excluding: [SafetyGuard.canonicalPath(URL(filePath: "/u/Downloads/ripristinato.zip"))]))
        #expect(plan.items.map(\.source.lastPathComponent) == ["nuovo.zip"])
    }

    @Test("Un file ripristinato non viene più spostato, neanche se torna con un altro nome", arguments: [false, true])
    func restoredFileStaysPut(nameTaken: Bool) async throws {
        let sandbox = try Sandbox()
        func add(_ contents: String) throws {
            let url = try sandbox.file("Downloads/fattura-gas.pdf", contents: contents)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)],
                                                  ofItemAtPath: url.path(percentEncoded: false))
        }
        try add("originale")
        let rules = AutoOrganizer.automaticRules(RuleSet.presets)
        let scanner = OrganizerScanner(engine: RuleEngine(home: sandbox.home), safetyGuard: sandbox.safetyGuard)
        let (layer, audit) = try sandbox.makeLayer()
        let plan = try #require(AutoOrganizer.plan(await scanner.preview(rules), rules: rules))
        _ = try await layer.execute(plan)
        if nameTaken { try add("un altro file con lo stesso nome") }
        #expect(try await layer.undo(batchID: plan.id).restored == 1)

        let excluded = Set(try await audit.restoredSources().map { SafetyGuard.canonicalPath(URL(filePath: $0)) })
        let preview = await scanner.preview(rules)
        #expect(preview.proposals.count == (nameTaken ? 2 : 1))
        #expect(AutoOrganizer.plan(preview, rules: rules, excluding: excluded) == nil)
    }

    @Test("Lo scanner conta i file ancora in scrittura")
    func waitingFiles() async throws {
        let sandbox = try Sandbox()
        try sandbox.file("Downloads/appena.zip", contents: "x")
        let scanner = OrganizerScanner(engine: RuleEngine(home: sandbox.home), safetyGuard: sandbox.safetyGuard)
        let preview = await scanner.preview(AutoOrganizer.automaticRules(RuleSet.presets))
        #expect(preview.proposals.isEmpty)
        #expect(preview.waitingFiles == 1)
    }
}
