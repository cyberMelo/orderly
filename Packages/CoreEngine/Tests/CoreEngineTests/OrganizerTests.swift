import Foundation
import Testing
@testable import CoreEngine

@Suite("Ordina File: regole, segnaposto, collisioni")
struct OrganizerTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }()

    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    static let now = date(2026, 12, 15)

    func engine(_ sandbox: Sandbox) -> RuleEngine {
        RuleEngine(home: sandbox.home, now: Self.now, calendar: Self.calendar)
    }

    func facts(_ url: URL, size: Int64 = 100, added: Date = OrganizerTests.date(2026, 3, 9), screenshot: Bool = false) -> FileFacts {
        FileFacts(url: url, sizeInBytes: size, created: added, modified: added, accessed: added, added: added, isScreenCapture: screenshot)
    }

    @Test("Segnaposto {year}/{month} e formati data")
    func placeholders() throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        let file = facts(sandbox.home.appending(path: "Downloads/Fattura Enel.pdf"))
        #expect(engine.render("~/Documents/Fatture/{year}/{month}", for: file, sanitizeSlashes: false) == "~/Documents/Fatture/2026/03")
        #expect(engine.render("{yyyy-MM-dd}_{originalName}", for: file) == "2026-03-09_Fattura Enel.pdf")
        #expect(engine.render("{name}.{ext} {kind} {sconosciuto}", for: file) == "Fattura Enel.pdf PDF {sconosciuto}")
    }

    @Test("Preset: fattura, screenshot, archivio, installer vecchio e nuovo")
    func presets() throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        // "File vecchi" ha un test a parte: qui i file di prova sono datati marzo e la coprirebbe.
        // Anche le regole di Download non preselezionate hanno un test a parte.
        let rules = RuleSet.presets.activeRules.filter(\.isPreselected)
        let downloads = sandbox.home.appending(path: "Downloads")

        let invoice = engine.evaluate(facts(downloads.appending(path: "Fattura_123.pdf")), rules: rules)
        #expect(invoice?.ruleNames == ["Fatture PDF"])
        #expect(invoice?.destination == sandbox.home.appending(path: "Documents/Fatture/2026/Fattura_123.pdf"))

        // Un PDF qualsiasi non è una fattura.
        #expect(engine.evaluate(facts(downloads.appending(path: "manuale.pdf")), rules: rules) == nil)

        let shot = engine.evaluate(facts(downloads.appending(path: "Istantanea 2026-03-09 alle 10.00.png")), rules: rules)
        #expect(shot?.destination == sandbox.home.appending(path: "Pictures/Screenshots/2026-03/Istantanea 2026-03-09 alle 10.00.png"))
        let flagged = engine.evaluate(facts(downloads.appending(path: "foto.png"), screenshot: true), rules: rules)
        #expect(flagged?.ruleNames == ["Screenshot"])
        #expect(engine.evaluate(facts(downloads.appending(path: "foto.png")), rules: rules) == nil)

        let archive = engine.evaluate(facts(downloads.appending(path: "progetto.tar.gz")), rules: rules)
        #expect(archive?.destination == downloads.appending(path: "Archivi/progetto.tar.gz"))

        let oldDMG = engine.evaluate(facts(downloads.appending(path: "Setup.dmg"), added: Self.date(2026, 12, 1)), rules: rules)
        #expect(oldDMG?.outcome == .trash)
        let newDMG = engine.evaluate(facts(downloads.appending(path: "Setup.dmg"), added: Self.date(2026, 12, 12)), rules: rules)
        #expect(newDMG == nil)

        // La regola archivi guarda solo Download, non la Scrivania.
        let desktopZip = engine.evaluate(facts(sandbox.home.appending(path: "Desktop/a.zip")), rules: rules)
        #expect(desktopZip == nil)
    }

    @Test("Priorità e stop dopo la prima regola")
    func priority() throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        let first = OrganizerRule(name: "PDF", priority: 1, sourceFolders: ["~/Downloads"],
                                  conditions: [.extensions(["pdf"])], actions: [.move(to: "~/Documents/PDF")])
        let second = OrganizerRule(name: "Grandi", priority: 2, sourceFolders: ["~/Downloads"],
                                   conditions: [.size(min: 50)], actions: [.move(to: "~/Documents/Grandi")])
        let file = facts(sandbox.home.appending(path: "Downloads/a.pdf"), size: 100)

        // L'ordine nell'array non conta: conta `priority`.
        let rules = RuleSet(rules: [second, first]).activeRules
        #expect(engine.evaluate(file, rules: rules)?.ruleNames == ["PDF"])

        // Senza stop, la seconda regola si applica dopo la prima? Solo se il file è ancora in una cartella controllata.
        var chained = first
        chained.stopProcessingAfterMatch = false
        chained.actions = [.rename("{yyyy-MM-dd}_{originalName}")]
        let result = engine.evaluate(file, rules: RuleSet(rules: [chained, second]).activeRules)
        #expect(result?.ruleNames == ["PDF", "Grandi"])
        #expect(result?.destination == sandbox.home.appending(path: "Documents/Grandi/2026-03-09_a.pdf"))

        // Regola disattivata: ignorata.
        var disabled = first
        disabled.enabled = false
        #expect(engine.evaluate(file, rules: RuleSet(rules: [disabled, second]).activeRules)?.ruleNames == ["Grandi"])
    }

    @Test("Condizioni: regex, wildcard, ANY, età")
    func conditions() throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        let file = facts(sandbox.home.appending(path: "Downloads/Report_Q3.XLSX"), size: 2_000_000)
        #expect(engine.matches(file, condition: .nameRegex(#"^Report_Q\d"#)))
        #expect(!engine.matches(file, condition: .nameRegex("(")))  // regex non valida: nessun match, nessun crash
        #expect(engine.matches(file, condition: .nameWildcard("report_*.xlsx")))
        #expect(!engine.matches(file, condition: .nameWildcard("report_?.xlsx")))
        #expect(engine.matches(file, condition: .extensions([".xlsx"])))
        #expect(engine.matches(file, condition: .kind(.spreadsheet)))
        #expect(engine.matches(file, condition: .size(min: 1_000_000, max: 3_000_000)))
        #expect(!engine.matches(file, condition: .size(max: 1_000)))
        #expect(engine.matches(file, condition: .olderThan(30)))
        #expect(!engine.matches(file, condition: .newerThan(30)))

        let any = OrganizerRule(name: "x", priority: 1, sourceFolders: ["~/Downloads"], match: .any,
                                conditions: [.extensions(["pdf"]), .nameContains(["report"])], actions: [.trash])
        #expect(engine.matches(file, rule: any))
        var all = any
        all.match = .all
        #expect(!engine.matches(file, rule: all))
    }

    @Test("Rinomina: estensione conservata e niente prefisso doppio")
    func renameIdempotent() throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        let rule = OrganizerRule(name: "Data", priority: 1, sourceFolders: ["~/Downloads"],
                                 conditions: [.kind(.image)], actions: [.rename("{yyyy-MM-dd}_{originalName}")])
        let first = engine.evaluate(facts(sandbox.home.appending(path: "Downloads/foto.jpg")), rules: [rule])
        #expect(first?.destination?.lastPathComponent == "2026-03-09_foto.jpg")
        #expect(first?.isRenameOnly == true)
        // Già rinominato: nessuna proposta.
        #expect(engine.evaluate(facts(sandbox.home.appending(path: "Downloads/2026-03-09_foto.jpg")), rules: [rule]) == nil)

        let short = OrganizerRule(name: "Breve", priority: 1, sourceFolders: ["~/Downloads"],
                                  conditions: [], actions: [.rename("foto-{year}")])
        #expect(engine.evaluate(facts(sandbox.home.appending(path: "Downloads/x.jpg")), rules: [short])?.destination?.lastPathComponent == "foto-2026.jpg")
    }

    @Test("Collisioni: suffisso (1), (2) o salta")
    func collisions() throws {
        let sandbox = try Sandbox()
        try sandbox.file("Documents/PDF/a.pdf", contents: "esistente")
        let target = sandbox.home.appending(path: "Documents/PDF/a.pdf")
        let p1 = OrganizerProposal(file: facts(sandbox.home.appending(path: "Downloads/a.pdf")), ruleIDs: [], ruleNames: ["r"], outcome: .move(to: target))
        let p2 = OrganizerProposal(file: facts(sandbox.home.appending(path: "Desktop/a.pdf")), ruleIDs: [], ruleNames: ["r"], outcome: .move(to: target))
        let preview = CollisionResolver.resolve([p1, p2])
        #expect(preview.proposals.map { $0.destination?.lastPathComponent } == ["a (1).pdf", "a (2).pdf"])
        #expect(preview.proposals.allSatisfy { $0.renamedForCollision })
        // Ricalcolando sul solo secondo file, prende (1): il primo non è stato scelto.
        let again = CollisionResolver.resolve([preview.proposals[1]])
        #expect(again.proposals.first?.destination?.lastPathComponent == "a (1).pdf")

        let s1 = OrganizerProposal(file: p1.file, ruleIDs: [], ruleNames: ["r"], outcome: .move(to: target), onCollision: .skip)
        let free = sandbox.home.appending(path: "Documents/PDF/b.pdf")
        let s2 = OrganizerProposal(file: facts(sandbox.home.appending(path: "Downloads/b.pdf")), ruleIDs: [], ruleNames: ["r"], outcome: .move(to: free), onCollision: .skip)
        let s3 = OrganizerProposal(file: facts(sandbox.home.appending(path: "Desktop/b.pdf")), ruleIDs: [], ruleNames: ["r"], outcome: .move(to: free), onCollision: .skip)
        let skipped = CollisionResolver.resolve([s1, s2, s3])
        #expect(skipped.proposals.map(\.file.url) == [s2.file.url])
        #expect(skipped.skipped.count == 2)
    }

    @Test("Scanner: ignora nascosti, download parziali e file appena modificati; poi esegue e annulla")
    func scanExecuteUndo() async throws {
        let sandbox = try Sandbox()
        let invoice = try sandbox.file("Downloads/fattura-luce.pdf", contents: "fattura")
        let archive = try sandbox.file("Downloads/foto.zip", contents: "zip")
        try sandbox.file("Downloads/film.mp4.crdownload", contents: "parziale")
        try sandbox.file("Downloads/.nascosto.zip", contents: "x")
        let fresh = try sandbox.file("Downloads/nuovo.zip", contents: "nuovo")
        let old = Self.date(2026, 3, 9)
        for url in [invoice, archive] {
            try FileManager.default.setAttributes([.modificationDate: old, .creationDate: old], ofItemAtPath: url.path(percentEncoded: false))
        }
        try FileManager.default.setAttributes([.modificationDate: Self.now], ofItemAtPath: fresh.path(percentEncoded: false))

        let scanner = OrganizerScanner(engine: engine(sandbox), safetyGuard: sandbox.safetyGuard)
        let preview = await scanner.preview(RuleSet.presets)
        #expect(Set(preview.proposals.map(\.file.name)) == ["fattura-luce.pdf", "foto.zip"])

        let (layer, _) = try sandbox.makeLayer()
        let plan = OrganizerPlanner.plan(preview.proposals)
        #expect(plan.module == .organizer)
        let result = try await layer.execute(plan)
        #expect(result.status == .completed)
        #expect(try sandbox.read(sandbox.home.appending(path: "Downloads/Archivi/foto.zip")) == "zip")
        let year = Calendar.current.component(.year, from: FileFacts.read(sandbox.home.appending(path: "Downloads/Archivi/foto.zip"))?.referenceDate ?? .now)
        #expect(FileSystem.itemExists(at: sandbox.home.appending(path: "Documents/Fatture/\(year)/fattura-luce.pdf")))

        _ = try await layer.undo(batchID: plan.id)
        #expect(try sandbox.read(invoice) == "fattura")
        #expect(try sandbox.read(archive) == "zip")
    }

    @Test("File vecchi: proposta alternativa, deselezionata, e mai per file appena arrivati")
    func oldFiles() async throws {
        let sandbox = try Sandbox()
        let engine = engine(sandbox)
        let rules = RuleSet.presets.activeRules
        #expect(rules.first?.name == "File vecchi")
        let downloads = sandbox.home.appending(path: "Downloads")
        let old = Self.date(2026, 3, 9)

        // Fattura non usata da 9 mesi: prima proposta "File vecchi".
        let invoice = FileFacts(url: downloads.appending(path: "fattura.pdf"), created: old, modified: old, added: old, lastOpened: old)
        #expect(engine.evaluate(invoice, rules: rules)?.ruleNames == ["File vecchi"])
        #expect(engine.evaluate(invoice, rules: rules)?.outcome == .trash)

        // Scaricata ieri (anche se creata tempo fa): non è vecchia.
        let fresh = FileFacts(url: downloads.appending(path: "fattura2.pdf"), created: old, modified: old,
                              added: Self.date(2026, 12, 14), lastOpened: nil)
        #expect(engine.evaluate(fresh, rules: rules)?.ruleNames == ["Fatture PDF"])

        // Aperta di recente: non è vecchia.
        let used = FileFacts(url: downloads.appending(path: "fattura3.pdf"), created: old, modified: old,
                             added: old, lastOpened: Self.date(2026, 12, 1))
        #expect(engine.evaluate(used, rules: rules)?.ruleNames == ["Fatture PDF"])

        // Selezione iniziale: l'alternativa "ordina", non il Cestino.
        let trash = try #require(engine.evaluate(invoice, rules: rules))
        let alternative = try #require(engine.evaluate(invoice, rules: rules.filter { $0.name != "File vecchi" }))
        let preview = OrganizerPreview(proposals: [trash, alternative])
        #expect(trash.id != alternative.id)
        #expect(preview.defaultSelection(rules: rules).map(\.id) == [alternative.id])
    }

    @Test("rules.json versione 1: aggiunge File vecchi in cima senza toccare le altre regole")
    func migration() throws {
        let sandbox = try Sandbox()
        let mine = OrganizerRule(name: "Mia", enabled: false, priority: 1, sourceFolders: ["~/Downloads"],
                                 conditions: [.extensions(["txt"])], actions: [.trash])
        try RuleStore.save(RuleSet(version: 1, rules: [mine]), home: sandbox.home)
        let loaded = try RuleStore.load(home: sandbox.home)
        #expect(loaded.version == RuleSet.currentVersion)
        #expect(Array(loaded.rules.map(\.name).prefix(2)) == ["File vecchi", "Mia"])
        #expect(loaded.rules.count == 2 + RuleSet.downloadRules(startingAt: 1).count)
        #expect(loaded.rules[1].priority == 2)
        #expect(loaded.rules[1].enabled == false)
        #expect(loaded.rules[0].preselected == false)
        // Salvato: la seconda lettura non aggiunge altro.
        #expect(try RuleStore.load(home: sandbox.home) == loaded)
    }

    @Test("rules.json: creato con i preset, riletto uguale, mai sovrascritto se non valido")
    func ruleStore() throws {
        let sandbox = try Sandbox()
        let loaded = try RuleStore.load(home: sandbox.home)
        #expect(loaded == RuleSet.presets.withSameIDs(as: loaded))
        #expect(FileSystem.itemExists(at: RuleStore.fileURL(home: sandbox.home)))
        #expect(try RuleStore.load(home: sandbox.home) == loaded)

        try Data("{ non valido".utf8).write(to: RuleStore.fileURL(home: sandbox.home))
        #expect(throws: (any Error).self) { try RuleStore.load(home: sandbox.home) }
        #expect(try sandbox.read(RuleStore.fileURL(home: sandbox.home)) == "{ non valido")
    }
}

@Suite("Regole per Download e file grandi")
struct DownloadRulesTests {
    private func facts(_ url: URL) -> FileFacts {
        let old = Date(timeIntervalSince1970: 1_750_000_000)
        return FileFacts(url: url, created: old, modified: old, added: old, lastOpened: nil)
    }

    @Test("Ogni gruppo finisce nella sua regola, tutte non preselezionate")
    func downloadRules() throws {
        let sandbox = try Sandbox()
        let engine = RuleEngine(home: sandbox.home)
        let rules = RuleSet.presets.activeRules.filter { $0.name != "File vecchi" }
        let downloads = sandbox.home.appending(path: "Downloads")
        func rule(_ name: String) -> String? { engine.evaluate(facts(downloads.appending(path: name)), rules: rules)?.ruleNames.first }

        #expect(rule("~$relazione.docx") == "Residui di Word")
        #expect(rule("BONIFICO_EURO_2024_01.pdf") == "Banca e fisco")
        #expect(rule("ISEE_2025.pdf") == "Banca e fisco")
        #expect(rule("WhatsApp Image 2025-03-01 at 10.00.jpeg") == "Foto e video WhatsApp")
        #expect(rule("CamScanner 01-02-2025.pdf") == "Scansioni")
        #expect(rule("CV-Mario.pdf") == "Contratti e CV")
        #expect(rule("Tesi_finale.docx") == "Scuola e tesi")
        #expect(rule("Modulo iscrizione.pdf") == "Moduli e deleghe")
        #expect(rule("Registro Presenze.xlsx") == "Registri e calendari")
        #expect(rule("IMG_1234.jpg") == "Altre immagini")
        #expect(rule("lezione.m4v") == "Video da Download")
        #expect(rule("canzone.mp3") == "Audio da Download")
        #expect(rule("Fattura_123.pdf") == "Fatture PDF")
        #expect(rule("Schermata 2025-01-01 alle 10.00.png") == "Screenshot")
        #expect(rule("manuale.pdf") == nil)
        // Parole simili ma non uguali non contano.
        #expect(rule("cvs-report.pdf") == nil)
        #expect(RuleSet.downloadRules(startingAt: 1).allSatisfy { !$0.isPreselected })
        // Il monitoraggio non le usa.
        let automatic = Set(AutoOrganizer.automaticRules(RuleSet.presets).rules.map(\.name))
        #expect(automatic.isDisjoint(with: RuleSet.downloadRules(startingAt: 1).map(\.name)))
    }

    @Test("Residui di Word: solo quelli vecchi, solo verso il Cestino")
    func officeLocks() async throws {
        let sandbox = try Sandbox()
        var old = try sandbox.file("Downloads/~$Tesi.docx")
        try sandbox.file("Downloads/~$Tesi nuova.docx")
        var invisible = try sandbox.file("Downloads/Tesi nascosta.docx")
        // Come fa Word: il file è nascosto.
        var hidden = URLResourceValues()
        hidden.isHidden = true
        try old.setResourceValues(hidden)
        try invisible.setResourceValues(hidden)
        for url in [old, invisible] {
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-30 * 86_400)], ofItemAtPath: url.path(percentEncoded: false))
        }
        var rules = RuleSet.presets
        // La data di aggiunta del file di prova è adesso: qui conta solo il nome.
        let index = try #require(rules.rules.firstIndex { $0.name == "Residui di Word" })
        rules.rules[index].conditions = [.nameRegex(#"^~\$"#)]
        let scanner = OrganizerScanner(engine: RuleEngine(home: sandbox.home), safetyGuard: sandbox.safetyGuard)
        let proposals = await scanner.preview(rules).proposals
        #expect(proposals.map(\.file.name) == ["~$Tesi.docx"])
        #expect(proposals.first?.ruleNames == ["Residui di Word"])
        #expect(proposals.first?.outcome == .trash)

        // Senza quella regola non finisce tra i documenti di scuola.
        rules.rules[index].enabled = false
        #expect(await scanner.preview(rules).proposals.isEmpty)
    }

    @Test("rules.json versione 2: aggiunge le regole di Download in coda, una volta sola")
    func migrationV3() throws {
        let sandbox = try Sandbox()
        let mine = OrganizerRule(name: "Scansioni", priority: 4, sourceFolders: ["~/Desktop"],
                                 conditions: [.extensions(["tiff"])], actions: [.trash])
        try RuleStore.save(RuleSet(version: 2, rules: [RuleSet.oldFilesRule(), mine]), home: sandbox.home)
        let loaded = try RuleStore.load(home: sandbox.home)
        #expect(loaded.version == 3)
        // La regola dell'utente con lo stesso nome resta com'è e non viene duplicata.
        #expect(loaded.rules.filter { $0.name == "Scansioni" } == [mine])
        #expect(loaded.rules.count == 2 + RuleSet.downloadRules(startingAt: 1).count - 1)
        #expect(loaded.rules.dropFirst(2).map(\.priority) == Array(5..<(5 + loaded.rules.count - 2)))
        #expect(try RuleStore.load(home: sandbox.home) == loaded)
    }

    @Test("File grandi: sopra la soglia, dal più grande, anche nelle sottocartelle")
    func largeFiles() throws {
        let sandbox = try Sandbox()
        try sandbox.file("Downloads/piccolo.txt", contents: "x")
        try sandbox.file("Downloads/medio.bin", contents: String(repeating: "a", count: 2_000))
        try sandbox.file("Downloads/sotto/grande.bin", contents: String(repeating: "b", count: 5_000))
        let result = LargeFileFinder(safetyGuard: sandbox.safetyGuard, threshold: 1_000)
            .search(in: [sandbox.home.appending(path: "Downloads")])
        #expect(result.files.map(\.url.lastPathComponent) == ["grande.bin", "medio.bin"])
        let plan = LargeFileFinder.trashPlan(result.files)
        #expect(plan.items.allSatisfy { $0.action == .trash })
        #expect(plan.isUndoable)
    }
}

@Suite("rules.json: protezione da sovrascritture")
struct RuleStoreSafetyTests {
    @Test("Non salva sopra modifiche fatte a mano e tiene una copia .bak")
    func changedOnDisk() throws {
        let sandbox = try Sandbox()
        _ = try RuleStore.load(home: sandbox.home)
        let readData = try #require(RuleStore.currentData(home: sandbox.home))

        // L'utente modifica il file a mano.
        let edited = Data("{\"version\":2,\"rules\":[]}".utf8)
        try edited.write(to: RuleStore.fileURL(home: sandbox.home))

        #expect(throws: RuleStore.StoreError.changedOnDisk) {
            try RuleStore.save(RuleSet.presets, expecting: readData, home: sandbox.home)
        }
        #expect(RuleStore.currentData(home: sandbox.home) == edited)

        // Salvando sulla versione giusta, la precedente finisce in rules.json.bak.
        try RuleStore.save(RuleSet.presets, expecting: edited, home: sandbox.home)
        #expect(try Data(contentsOf: RuleStore.backupURL(home: sandbox.home)) == edited)
    }

    @Test("Copie con data: create su richiesta, al massimo 10")
    func datedBackups() throws {
        let sandbox = try Sandbox()
        _ = try RuleStore.load(home: sandbox.home)
        try RuleStore.save(RuleSet.presets, home: sandbox.home)
        #expect(RuleStore.datedBackups(home: sandbox.home).isEmpty)
        let folder = RuleStore.fileURL(home: sandbox.home).deletingLastPathComponent()
        for i in 0..<12 {
            try Data("{}".utf8).write(to: folder.appending(path: "rules-2026-01-\(String(format: "%02d", i + 1))-000000.json"))
        }
        try RuleStore.save(RuleSet.presets, datedBackup: true, home: sandbox.home)
        let backups = RuleStore.datedBackups(home: sandbox.home)
        #expect(backups.count == RuleStore.datedBackupLimit)
        #expect(!backups.contains { $0.lastPathComponent == "rules-2026-01-01-000000.json" })
    }
}

extension RuleSet {
    /// I preset generano UUID nuovi a ogni chiamata: per confrontarli si copiano gli ID.
    func withSameIDs(as other: RuleSet) -> RuleSet {
        var copy = self
        for index in copy.rules.indices where index < other.rules.count {
            copy.rules[index].id = other.rules[index].id
        }
        return copy
    }
}

@Suite("Duplicati: ricerca in 3 stadi")
struct DuplicateFinderTests {
    @Test("Trova i file identici, non quelli con stessa dimensione ma contenuto diverso")
    func findsIdentical() async throws {
        let sandbox = try Sandbox()
        let big = String(repeating: "a", count: 20_000)
        // Stessa dimensione, stessi primi e ultimi 4 KB, ma diverso nel mezzo: lo scarta solo lo stadio 3.
        var middle = Array(big)
        middle[10_000] = "b"
        try sandbox.file("Documents/originale.txt", contents: big)
        try sandbox.file("Downloads/originale (1).txt", contents: big)
        try sandbox.file("Downloads/sub/copia.txt", contents: big)
        try sandbox.file("Downloads/diverso.txt", contents: String(middle))
        try sandbox.file("Downloads/piccolo1.txt", contents: "xy")
        try sandbox.file("Downloads/piccolo2.txt", contents: "xz")
        try sandbox.file("Downloads/vuoto1.txt", contents: "")
        try sandbox.file("Downloads/vuoto2.txt", contents: "")
        try sandbox.file("Downloads/progetto/node_modules/lib/copia-dipendenza.txt", contents: big)
        try sandbox.file("Downloads/app/package.json", contents: "{}")
        try sandbox.file("Downloads/app/out/copia-compilata.txt", contents: big)
        // "build" senza file di progetto accanto è una cartella normale: si confronta.
        try sandbox.file("Downloads/foto/build/terza.txt", contents: big)

        let finder = DuplicateFinder(safetyGuard: sandbox.safetyGuard)
        let groups = await finder.find(in: [sandbox.home.appending(path: "Documents"), sandbox.home.appending(path: "Downloads")])
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.files.count == 4)
        #expect(group.original.url.lastPathComponent != "originale (1).txt")
        #expect(group.reclaimableBytes == 60_000)
        #expect(!group.files.contains { $0.url.lastPathComponent == "copia-compilata.txt" })
        #expect(!group.files.contains { $0.url.lastPathComponent == "diverso.txt" })
    }

    @Test("Cartelle sovrapposte: lo stesso file non è un duplicato di sé stesso")
    func overlappingFolders() async throws {
        let sandbox = try Sandbox()
        try sandbox.file("Downloads/a/x.bin", contents: "uguale")
        let finder = DuplicateFinder(safetyGuard: sandbox.safetyGuard)
        let groups = await finder.find(in: [sandbox.home.appending(path: "Downloads"), sandbox.home.appending(path: "Downloads/a")])
        #expect(groups.isEmpty)
    }

    @Test("Piano duplicati: tiene l'originale scelto e cestina il resto")
    func duplicatesPlan() async throws {
        let sandbox = try Sandbox()
        let a = try sandbox.file("Documents/a.txt", contents: "stesso")
        let b = try sandbox.file("Downloads/b.txt", contents: "stesso")
        let finder = DuplicateFinder(safetyGuard: sandbox.safetyGuard)
        let groups = await finder.find(in: [sandbox.home.appending(path: "Documents"), sandbox.home.appending(path: "Downloads")])
        let group = try #require(groups.first)
        let plan = OrganizerPlanner.duplicatesPlan(groups, keeping: [group.id: b])
        #expect(plan.items.map { SafetyGuard.canonicalPath($0.source) } == [SafetyGuard.canonicalPath(a)])
        #expect(plan.items.allSatisfy { $0.action == .trash })
        #expect(plan.module == .duplicates)
    }

    @Test("Copie evidenti preselezionate, copie in cartelle diverse no")
    func obviousCopies() {
        let a = DuplicateFile(url: URL(filePath: "/u/Downloads/foto.jpg"), sizeInBytes: 10)
        let b = DuplicateFile(url: URL(filePath: "/u/Downloads/foto (1).jpg"), sizeInBytes: 10)
        let c = DuplicateFile(url: URL(filePath: "/u/Downloads/altro nome.jpg"), sizeInBytes: 10)
        let d = DuplicateFile(url: URL(filePath: "/u/Progetti/x/foto.jpg"), sizeInBytes: 10)
        #expect(DuplicateGroup(id: "1", sizeInBytes: 10, files: [a, b]).isObviousCopy)
        #expect(DuplicateGroup(id: "2", sizeInBytes: 10, files: [a, c]).isObviousCopy)
        #expect(!DuplicateGroup(id: "3", sizeInBytes: 10, files: [a, d]).isObviousCopy)
    }

    @Test("Nomi che sembrano copie")
    func copyNames() {
        #expect(DuplicateFinder.looksLikeCopy("foto (1).jpg"))
        #expect(DuplicateFinder.looksLikeCopy("doc copia.pdf"))
        #expect(DuplicateFinder.looksLikeCopy("doc copy 2.pdf"))
        #expect(!DuplicateFinder.looksLikeCopy("copiatrice.pdf"))
        #expect(!DuplicateFinder.looksLikeCopy("2026 (finale).pdf"))
    }
}
