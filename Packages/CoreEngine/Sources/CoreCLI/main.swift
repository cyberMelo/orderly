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

case "help", "--help", "-h":
    print(usage)

default:
    fail(usage)
}
