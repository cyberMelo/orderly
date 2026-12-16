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

### Certificato di firma, in breve

`create-signing-certificate.sh` crea nel Portachiavi di login un certificato self-signed "Orderly Local Signing" per la firma del codice. Alla prima build macOS chiede la password per usare la chiave: rispondi **Consenti sempre**, così non la chiede più. Per farlo a mano: Accesso Portachiavi › Assistente Certificato › Crea un certificato, nome "Orderly Local Signing", tipo "Firma del codice". Il certificato e la chiave non vanno mai nel repository.

## Uso quotidiano

- **Panoramica**: spazio disco e azioni consigliate (file da ordinare, spazio sicuro da liberare, residui di app).
- **Ordina File**: anteprima Da → A secondo le regole di `~/Library/Application Support/Orderly/rules.json`, regole modificabili, ricerca duplicati in 3 stadi (i file iCloud non scaricati vengono saltati). Regole pronte per Download (banca e fisco, WhatsApp, scansioni, contratti e CV, scuola, moduli, registri, immagini, video, audio, residui di Word), tutte non preselezionate: il monitoraggio non le applica da solo. Vista **File grandi** (soglia 50 MB–1 GB) per scegliere a mano cosa mandare nel Cestino.
- **Pulizia Disco** e **Disinstalla App**: sempre con anteprima e conferma.
- **Avvio**: i programmi di terze parti che macOS avvia da solo (LaunchAgents del tuo utente, LaunchAgents e LaunchDaemons di sistema). Mai elementi Apple, niente preselezioni; i residui con programma mancante sono segnalati. "Disattiva" sposta il plist nel Cestino (quelli di sistema nella quarantena, con password) e si ripristina dalla Cronologia; vale dal prossimo accesso. Le app in "Apri all'accesso" e gli agenti dentro le app si gestiscono in Impostazioni › Elementi di login (c'è il pulsante).
- **Paperless** (Impostazioni, ⌘,): se attivi l'integrazione e inserisci indirizzo e token (o utente e password, salvati nel Portachiavi), accanto ai PDF e ai documenti in Ordina File compare "Invia a Paperless". Orderly aspetta che Paperless confermi l'archiviazione; se l'hai scelto, solo allora il file va nel Cestino (ripristinabile). Facoltativo: un tag per i documenti inviati.
- **Cronologia**: ogni operazione con i suoi file; si annulla tutta o un file alla volta.
- **Barra dei menu**: riepilogo, scorciatoie e interruttori del monitoraggio.

## Monitoraggio (barra dei menu)

- **Monitoraggio Download**: qualche secondo dopo l'arrivo di un **nuovo** file (non quelli già presenti quando lo accendi), Orderly applica da solo le regole attive e preselezionate che **spostano o rinominano** (mai quelle che mandano nel Cestino, come "File vecchi" o "Vecchi installer"). Ignora i download in corso (`.download`, `.crdownload`, `.part`, `.tmp`, `.opdownload`) e i file modificati negli ultimi secondi. Ogni spostamento è nella Cronologia, con una notifica. Un file ripristinato dalla Cronologia, o a cui hai tolto la spunta in Anteprima, non viene più spostato in automatico.
- **Rileva app cestinate**: quando trascini un'app nel Cestino, una notifica dice quanti file collegati restano; cliccandola si apre Disinstalla App con quei file.
- **Apri Orderly all'accesso**: il monitoraggio funziona solo con Orderly aperta. Chiudere la finestra lascia Orderly nella barra dei menu; per uscire usa "Esci".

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
4. ✅ Ordina File e Duplicati
5. ✅ Interfaccia completa e Menu Bar
6. ✅ Monitoraggio cartelle e rifinitura
7. ✅ Programmi all'avvio
