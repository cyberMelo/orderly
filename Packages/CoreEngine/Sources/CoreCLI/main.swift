import AppKit
import CoreEngine
import Foundation

// orderly-cli: prova i moduli di Orderly dal Terminale.
// Per sicurezza ogni comando che tocca file è in anteprima, salvo `--execute`.

let usage = """
uso: orderly-cli <comando> [opzioni]

  fda                              Controlla l'Accesso completo al disco
  check <percorso>...              Dice se Orderly può toccare questi percorsi
  trash [--execute] <percorso>...  Mostra (o esegue con --execute) lo spostamento nel Cestino
  history [--limit N]              Elenca le ultime operazioni registrate
  undo <id-operazione>             Annulla un'operazione e ripristina i file

  apps                             Elenca le app installate (escluse quelle Apple)
  leftovers <app>                  Mostra i file collegati a un'app (nome, Bundle ID o percorso .app)
  uninstall [--execute] <app>      Anteprima (o esecuzione) della disinstallazione completa
  orphans                          Elenca i possibili residui di app già rimosse

  clean [--safe] [--execute]       Mostra cosa si può pulire (con --safe solo le voci consigliate)
  snapshots                        Elenca gli snapshot locali di Time Machine
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func format(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func url(_ argument: String) -> URL {
    let expanded = (argument as NSString).expandingTildeInPath
    return URL(filePath: expanded, relativeTo: URL(filePath: FileManager.default.currentDirectoryPath)).absoluteURL
}

func openLayer() -> (SafetyLayer, AuditLogger) {
    do {
        let audit = try AuditLogger(databaseURL: OrderlyPaths.auditDatabase())
        return (SafetyLayer(audit: audit), audit)
    } catch {
        fail(error.localizedDescription)
    }
}

func findApp(_ query: String) async -> InstalledApp {
    if query.lowercased().hasSuffix(".app"), let app = PlistParser.app(at: url(query)) {
        var app = app
        app.sizeInBytes = FileSystem.allocatedSize(of: app.url)
        return app
    }
    let apps = await AppScanner().scan()
    let lowered = query.lowercased()
    if let app = apps.first(where: { $0.bundleIdentifier.lowercased() == lowered || $0.title.lowercased() == lowered || $0.name.lowercased() == lowered }) {
        return app
    }
    fail("App \"\(query)\" non trovata. Usa `orderly-cli apps` per l'elenco.")
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage) }
arguments.removeFirst()

let safetyGuard = SafetyGuard()

switch command {
case "fda":
    let status = FullDiskAccessChecker().check()
    switch status {
    case .granted: print("Accesso completo al disco: attivo")
    case .denied: print("Accesso completo al disco: NON attivo. Attivalo in Impostazioni di Sistema › Privacy e sicurezza.")
    case .unknown: print("Accesso completo al disco: non determinabile")
    }

case "check":
    guard !arguments.isEmpty else { fail(usage) }
    for argument in arguments {
        let target = url(argument)
        do {
            try safetyGuard.validate(target)
            print("OK        \(target.path(percentEncoded: false))")
        } catch {
            print("PROTETTO  \(target.path(percentEncoded: false))  (\(error.localizedDescription))")
        }
    }

case "trash":
    let execute = arguments.contains("--execute")
    let paths = arguments.filter { $0 != "--execute" && $0 != "--dry-run" }
    guard !paths.isEmpty else { fail(usage) }
    let items = paths.map(url).map { source in
        ExecutionItem(source: source, action: .trash, sizeInBytes: FileSystem.allocatedSize(of: source),
                      reason: "Richiesto da riga di comando")
    }
    let plan = ExecutionPlan(module: .manual, title: "Cestino da riga di comando",
                             detail: "\(items.count) elementi", items: items)
    print("Anteprima (\(items.count) elementi, \(format(plan.totalBytes))):")
    for item in items {
        let verdict = safetyGuard.isAllowed(item.source) ? "→ Cestino" : "BLOCCATO"
        print("  \(verdict)  \(item.source.path(percentEncoded: false))  \(format(item.sizeInBytes))")
    }
    guard execute else {
        print("\nNessun file toccato. Aggiungi --execute per procedere.")
        exit(0)
    }
    let (layer, _) = openLayer()
    do {
        let result = try await layer.execute(plan)
        print("\nFatto: \(result.succeeded) spostati, \(result.failures.count) errori. ID operazione: \(result.batchID.uuidString)")
        for failure in result.failures { print("  errore: \(failure.source.lastPathComponent): \(failure.message)") }
    } catch {
        fail(error.localizedDescription)
    }

case "history":
    var limit = 20
    if let index = arguments.firstIndex(of: "--limit"), index + 1 < arguments.count, let n = Int(arguments[index + 1]) {
        limit = n
    }
    let (_, audit) = openLayer()
    do {
        let batches = try await audit.batches(limit: limit)
        if batches.isEmpty { print("Nessuna operazione registrata.") }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        for batch in batches {
            print("\(batch.id.uuidString)  \(formatter.string(from: batch.createdAt))  [\(batch.module.displayName)] \(batch.title) — \(batch.itemCount) voci, \(format(batch.totalBytes)), stato: \(batch.status.rawValue)")
        }
    } catch {
        fail(error.localizedDescription)
    }

case "undo":
    guard let raw = arguments.first, let id = UUID(uuidString: raw) else { fail(usage) }
    let (layer, _) = openLayer()
    do {
        let result = try await layer.undo(batchID: id)
        print("Ripristinati \(result.restored) elementi. Stato: \(result.status.rawValue)")
        for failure in result.failures { print("  \(failure)") }
    } catch {
        fail(error.localizedDescription)
    }

case "apps":
    let apps = await AppScanner().scan()
    for app in apps {
        let used = app.lastUsedDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "mai/sconosciuto"
        print("\(app.title.padding(toLength: 32, withPad: " ", startingAt: 0)) \(format(app.sizeInBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(used.padding(toLength: 14, withPad: " ", startingAt: 0)) \(app.bundleIdentifier)")
    }
    print("\n\(apps.count) app")

case "leftovers", "uninstall":
    let execute = arguments.contains("--execute")
    guard let query = arguments.first(where: { $0 != "--execute" && $0 != "--dry-run" }) else { fail(usage) }
    let app = await findApp(query)
    let leftovers = await LeftoverFinder().leftovers(for: app, installed: AppScanner().scan(includeDetails: false))
    let running = RunningApps.isRunning(bundleIdentifier: app.bundleIdentifier)
    print("\(app.title) \(app.version ?? "") · \(app.bundleIdentifier)\(running ? " · IN ESECUZIONE" : "")")
    print("  App: \(app.url.path(percentEncoded: false))  \(format(app.sizeInBytes))")
    for leftover in leftovers {
        let lock = leftover.requiresAdmin ? " [richiede password]" : ""
        print("  \(format(leftover.sizeInBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(leftover.url.path(percentEncoded: false))\(lock)\n             \(leftover.reason)")
    }
    if leftovers.isEmpty { print("  Nessun file collegato trovato.") }
    guard command == "uninstall" else { exit(0) }
    let plan: ExecutionPlan
    do {
        plan = try UninstallPlanner().plan(for: app, leftovers: leftovers)
    } catch {
        fail(error.localizedDescription)
    }
    print("\nTotale da rimuovere: \(format(plan.totalBytes)) in \(plan.items.count) elementi\(plan.requiresAdmin ? " (servirà la password)" : "")")
    guard execute else {
        print("Nessun file toccato. Aggiungi --execute per procedere.")
        exit(0)
    }
    if running, !(await RunningApps.quit(bundleIdentifier: app.bundleIdentifier)) {
        fail("\(app.title) è ancora in esecuzione: chiudila e riprova.")
    }
    let (layer, _) = openLayer()
    do {
        let result = try await layer.execute(plan)
        print("Fatto: \(result.succeeded) elementi spostati, \(result.failures.count) errori. ID operazione: \(result.batchID.uuidString)")
        for failure in result.failures { print("  errore: \(failure.source.lastPathComponent): \(failure.message)") }
    } catch {
        fail(error.localizedDescription)
    }

case "orphans":
    let installed = await AppScanner().scan(includeDetails: false)
    let groups = OrphanScanner().scan(installed: installed)
    for group in groups {
        let confidence = group.confidence == .high ? "probabile" : "da verificare"
        print("\(format(group.sizeInBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(group.bundleIdentifier)  (\(confidence))")
        for item in group.items { print("             \(item.url.path(percentEncoded: false))") }
    }
    print("\n\(groups.count) possibili residui, \(format(groups.reduce(0) { $0 + $1.sizeInBytes })) in totale. Nessun file toccato.")

case "clean":
    let execute = arguments.contains("--execute")
    let onlySafe = arguments.contains("--safe")
    let settings = CleanerSettings.load()
    let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    let results = await CleanerScanner(settings: settings, runningBundleIDs: running)
        .scan(CleanerTarget.defaults(settings: settings))
    for category in CleanerCategory.allCases {
        print("\n\(category.title) (\(category.badge))")
        for result in results where result.target.category == category {
            let mark = CleanerPlanner.recommended(results).contains(result.id) ? "[x]" : "[ ]"
            print("  \(mark) \(result.target.title.padding(toLength: 36, withPad: " ", startingAt: 0)) \(format(result.sizeInBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(result.items.count) elementi  \(result.target.displayPath)")
        }
    }
    let chosen = onlySafe ? results.filter { CleanerPlanner.recommended(results).contains($0.id) } : []
    if !chosen.isEmpty {
        let plan = CleanerPlanner.plan(chosen)
        print("\nConsigliati: \(format(plan.totalBytes)) in \(plan.items.count) elementi.")
        if execute {
            let (layer, _) = openLayer()
            do {
                let result = try await layer.execute(plan)
                print("Fatto: \(result.succeeded) elementi nel Cestino, \(result.failures.count) errori. ID operazione: \(result.batchID.uuidString)")
            } catch {
                fail(error.localizedDescription)
            }
            exit(0)
        }
    }
    print("\nNessun file toccato. Usa --safe --execute per spostare nel Cestino solo le voci consigliate.")

case "snapshots":
    do {
        let snapshots = try APFSSnapshotManager.list()
        if snapshots.isEmpty { print("Nessuno snapshot locale.") }
        for snapshot in snapshots { print(snapshot.name) }
    } catch {
        fail(error.localizedDescription)
    }

case "help", "--help", "-h":
    print(usage)

default:
    fail(usage)
}
