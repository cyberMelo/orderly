# Orderly

Utility nativa per macOS 26 (Apple Silicon) per pulire il disco, disinstallare le app con i loro residui e mettere in ordine i file. Uso personale, fuori dal Mac App Store.

Principio base: **niente viene toccato senza anteprima e conferma, tutto passa dal Cestino (o dalla quarantena) ed è annullabile dalla Cronologia.**

## Requisiti

- Mac con Apple Silicon e macOS 26 o successivo
- Xcode 26
- XcodeGen: `brew install xcodegen`

## Primo avvio

```bash
# 1. Una volta sola: certificato self-signed per la firma (macOS chiede la password)
./scripts/create-signing-certificate.sh

# 2. Test del motore
./scripts/test.sh

# 3. Build dell'app
./scripts/build.sh
open build/Build/Products/Debug/Orderly.app
```

Poi in **Impostazioni di Sistema › Privacy e sicurezza › Accesso completo al disco** aggiungi Orderly. Grazie al certificato stabile il permesso resta valido tra una build e l'altra.

## Riga di comando

```bash
cd Packages/CoreEngine
swift run orderly-cli fda                      # stato dell'Accesso completo al disco
swift run orderly-cli check ~/Downloads /System  # cosa è protetto
swift run orderly-cli trash ~/Downloads/x.dmg  # anteprima, non tocca nulla
swift run orderly-cli trash --execute ~/Downloads/x.dmg
swift run orderly-cli history
swift run orderly-cli undo <id>
swift run orderly-cli apps                     # app installate
swift run orderly-cli leftovers Spotify        # file collegati a un'app
swift run orderly-cli uninstall Spotify        # anteprima della disinstallazione
swift run orderly-cli orphans                  # residui di app già rimosse
swift run orderly-cli clean                    # spazio recuperabile per voce
swift run orderly-cli clean --safe --execute   # solo voci consigliate, nel Cestino
swift run orderly-cli snapshots                # snapshot locali di Time Machine
swift run orderly-cli rules                    # regole di Ordina File (rules.json)
swift run orderly-cli organize                 # anteprima dell'ordine, non tocca nulla
swift run orderly-cli duplicates ~/Downloads   # file identici (3 stadi: dimensione, 4+4 KB, SHA-256)
```

Le preferenze della pulizia (percorsi protetti, soglie d'età, cartella dei progetti) sono in `~/Library/Application Support/Orderly/cleaner.json`.

## Struttura

```
project.yml                  XcodeGen (arm64, macOS 26.0)
App/                         App SwiftUI
Packages/CoreEngine/
  Sources/CoreEngine/
    Safety/                  SafetyGuard, ExecutionPlan, SafetyLayer, TrashManager,
                             AuditLogger (SQLite), PrivilegedRunner
    Permissions/             FullDiskAccessChecker
    Uninstaller/             AppScanner, PlistParser, LeftoverFinder, OrphanScanner,
                             UninstallPlanner, RunningApps
    Cleaner/                 CleanerTarget, CleanerScanner, CleanerPlanner,
                             CleanerSettings, APFSSnapshotManager
    Support/                 Log, percorsi, utilità filesystem
  Sources/CoreCLI/           orderly-cli
  Tests/CoreEngineTests/     test su cartelle temporanee
scripts/                     build, test, certificato
```

## Sicurezza

- `SafetyGuard` blocca sempre `/`, `/System`, `/usr`, `/bin`, `/sbin`, `/private`, `/Library` e le sue cartelle principali, `/Applications`, la home e le sue cartelle principali, Portachiavi, `.ssh`, i dati di Orderly e le app Apple.
- Solo `SafetyLayer` sposta, rinomina o cestina file. Non sovrascrive mai: in caso di conflitto usa `nome (1).ext`.
- I file di sistema (es. in `/Library`) richiedono la password: finiscono nella quarantena `~/Library/Application Support/Orderly/Quarantine/<operazione>` e si ripristinano dalla Cronologia, dove si può anche svuotare la quarantena (eliminazione definitiva, con password).
- Ogni operazione è registrata in `~/Library/Application Support/Orderly/history.sqlite`.

## Fasi

1. ✅ Fondamenta e sicurezza (+ scheletro dell'interfaccia)
2. ✅ Disinstalla App (app installate con residui, residui orfani)
3. ✅ Pulizia Disco (cache, log, installer, allegati Mail, backup iOS, snapshot, strumenti sviluppatore)
4. Ordina File e Duplicati
5. Interfaccia completa e Menu Bar
6. Monitoraggio cartelle e rifinitura
