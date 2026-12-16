import Foundation

/// Un programma che macOS avvia da solo: un LaunchAgent (all'accesso) o un LaunchDaemon (all'accensione).
public struct StartupItem: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        /// ~/Library/LaunchAgents: solo per te, si toglie senza password.
        case userAgent
        /// /Library/LaunchAgents: per tutti gli utenti, serve la password.
        case systemAgent
        /// /Library/LaunchDaemons: servizi di sistema (driver, VPN, aggiornamenti), serve la password.
        case systemDaemon
        /// Dentro un'app: macOS lo gestisce in Impostazioni › Elementi di login. Solo da mostrare.
        case appManaged

        public var displayName: String {
            switch self {
            case .userAgent: "Del tuo utente"
            case .systemAgent: "Per tutti gli utenti"
            case .systemDaemon: "Servizio di sistema"
            case .appManaged: "Gestito da macOS"
            }
        }
    }

    /// Quando parte.
    public enum Schedule: String, Sendable {
        /// Resta sempre attivo: se si chiude, macOS lo riavvia.
        case alwaysRunning
        /// Parte all'accesso o all'accensione.
        case atLogin
        /// Parte a intervalli o a orari fissi.
        case periodic
        /// Parte solo quando serve (es. quando cambia una cartella o arriva una richiesta).
        case onDemand
        /// Il plist è leggibile solo da root.
        case unknown

        public var displayName: String {
            switch self {
            case .unknown: "Non leggibile"
            case .alwaysRunning: "Sempre attivo"
            case .atLogin: "All'avvio"
            case .periodic: "Periodico"
            case .onDemand: "Solo quando serve"
            }
        }
    }

    public var id: URL { plistURL }
    public let plistURL: URL
    public let label: String
    public let kind: Kind
    /// Eseguibile avviato (`Program` o il primo di `ProgramArguments`).
    public let program: String?
    public let programExists: Bool
    /// App a cui appartiene, se riconosciuta.
    public let appName: String?
    public let schedule: Schedule
    /// `Disabled` nel plist: macOS lo ignora già.
    public let disabledInPlist: Bool
    /// In esecuzione ora (noto solo per gli elementi del tuo utente).
    public var isRunning: Bool?
    /// Il plist è leggibile solo da root: non si sa cosa avvia, ma si può comunque disattivare.
    public let isUnreadable: Bool

    public init(plistURL: URL, label: String, kind: Kind, program: String?, programExists: Bool,
                appName: String?, schedule: Schedule, disabledInPlist: Bool, isRunning: Bool? = nil,
                isUnreadable: Bool = false) {
        self.isUnreadable = isUnreadable
        self.plistURL = plistURL
        self.label = label
        self.kind = kind
        self.program = program
        self.programExists = programExists
        self.appName = appName
        self.schedule = schedule
        self.disabledInPlist = disabledInPlist
        self.isRunning = isRunning
    }

    public var requiresAdmin: Bool { kind == .systemAgent || kind == .systemDaemon }
    /// Si può disattivare da Orderly (gli elementi dentro le app no: li gestisce macOS).
    public var canDisable: Bool { kind != .appManaged }
    /// Il programma non c'è più: è un residuo di un'app rimossa.
    public var isLeftover: Bool { program != nil && !programExists }

    /// Nome da mostrare: l'app se nota, altrimenti l'etichetta.
    public var title: String { appName ?? label }
}

/// Legge i LaunchAgents/LaunchDaemons installati da terzi. Mai elementi Apple. Sola lettura.
public struct StartupScanner: Sendable {
    public struct Location: Sendable {
        public let url: URL
        public let kind: StartupItem.Kind
        public init(url: URL, kind: StartupItem.Kind) {
            self.url = url
            self.kind = kind
        }
    }

    public let locations: [Location]
    public let fileExists: @Sendable (String) -> Bool

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        locations: [Location]? = nil,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.locations = locations ?? [
            Location(url: home.appending(path: "Library/LaunchAgents"), kind: .userAgent),
            Location(url: URL(filePath: "/Library/LaunchAgents"), kind: .systemAgent),
            Location(url: URL(filePath: "/Library/LaunchDaemons"), kind: .systemDaemon),
        ]
        self.fileExists = fileExists
    }

    /// `installed` serve a dare un nome agli elementi (es. "Google Chrome" invece di com.google.keystone.agent)
    /// e a elencare quelli che stanno dentro le app.
    public func scan(installed: [InstalledApp] = [], runningLabels: Set<String>? = nil) -> [StartupItem] {
        var items: [StartupItem] = []
        for location in locations {
            guard let children = try? FileManager.default.contentsOfDirectory(at: location.url, includingPropertiesForKeys: nil) else { continue }
            for url in children where url.pathExtension.lowercased() == "plist" {
                guard var item = item(at: url, kind: location.kind, installed: installed)
                    ?? unreadableItem(at: url, kind: location.kind, installed: installed) else { continue }
                if location.kind == .userAgent, let runningLabels {
                    item.isRunning = runningLabels.contains(item.label)
                }
                items.append(item)
            }
        }
        for app in installed where !app.isAppleApp {
            let folder = app.url.appending(path: "Contents/Library/LaunchAgents")
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for url in children where url.pathExtension.lowercased() == "plist" {
                guard let item = item(at: url, kind: .appManaged, installed: [], ownerName: app.title) else { continue }
                items.append(item)
            }
        }
        return items.sorted {
            if $0.kind != $1.kind { return Self.order($0.kind) < Self.order($1.kind) }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private static func order(_ kind: StartupItem.Kind) -> Int {
        StartupItem.Kind.allCases.firstIndex(of: kind) ?? 0
    }

    func item(at url: URL, kind: StartupItem.Kind, installed: [InstalledApp], ownerName: String? = nil) -> StartupItem? {
        guard let plist = PlistParser.dictionary(at: url) else { return nil }
        let label = (plist["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
        if Self.isApple(label) { return nil }
        let program = Self.program(of: plist)
        let programExists = program.map { !$0.hasPrefix("/") || fileExists($0) } ?? true
        if let program, Self.isApple(programPath: program) { return nil }
        return StartupItem(
            plistURL: url,
            label: label,
            kind: kind,
            program: program,
            programExists: programExists,
            appName: ownerName ?? Self.appName(label: label, program: program, installed: installed),
            schedule: Self.schedule(of: plist),
            disabledInPlist: (plist["Disabled"] as? Bool) ?? false
        )
    }

    /// Il programma avviato davvero: con `open /percorso/App.app` conta l'app aperta, non `open`.
    static func program(of plist: [String: Any]) -> String? {
        let arguments = (plist["ProgramArguments"] as? [String]) ?? []
        let program = (plist["Program"] as? String) ?? arguments.first
        if program == "open" || program == "/usr/bin/open",
           let target = arguments.dropFirst().first(where: { $0.hasPrefix("/") }) {
            return target
        }
        return program
    }

    /// Plist leggibile solo da root: si mostra comunque, con l'etichetta presa dal nome del file.
    func unreadableItem(at url: URL, kind: StartupItem.Kind, installed: [InstalledApp]) -> StartupItem? {
        guard !FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else { return nil }
        let label = url.deletingPathExtension().lastPathComponent
        if Self.isApple(label) { return nil }
        return StartupItem(plistURL: url, label: label, kind: kind, program: nil, programExists: true,
                           appName: Self.appName(label: label, program: nil, installed: installed),
                           schedule: .unknown, disabledInPlist: false, isUnreadable: true)
    }

    static func isApple(_ label: String) -> Bool {
        label.lowercased().hasPrefix("com.apple.")
    }

    /// Programmi di macOS stesso: non si toccano anche se il plist ha un'etichetta diversa.
    static func isApple(programPath: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { programPath.hasPrefix($0) }
    }

    static func schedule(of plist: [String: Any]) -> StartupItem.Schedule {
        let keepAlive: Bool = switch plist["KeepAlive"] {
        case let value as Bool: value
        case is [String: Any]: true
        default: false
        }
        if keepAlive { return .alwaysRunning }
        if (plist["RunAtLoad"] as? Bool) == true { return .atLogin }
        if plist["StartInterval"] != nil || plist["StartCalendarInterval"] != nil { return .periodic }
        return .onDemand
    }

    /// Nome dell'app: dal percorso del programma (…/Nome.app/…) o dal Bundle ID più simile.
    static func appName(label: String, program: String?, installed: [InstalledApp]) -> String? {
        if let program, let range = program.range(of: ".app/") {
            let bundlePath = String(program[..<range.lowerBound]) + ".app"
            if let app = installed.first(where: { SafetyGuard.canonicalPath($0.url) == SafetyGuard.canonicalPath(URL(filePath: bundlePath)) }) {
                return app.title
            }
            return URL(filePath: bundlePath).deletingPathExtension().lastPathComponent
        }
        let id = label.lowercased()
        // Il Bundle ID più lungo che è prefisso dell'etichetta (com.vendor.app.helper → com.vendor.app).
        let match = installed
            .filter { let app = $0.bundleIdentifier.lowercased(); return id == app || id.hasPrefix(app + ".") }
            .max { $0.bundleIdentifier.count < $1.bundleIdentifier.count }
        return match?.title
    }

    // MARK: - Processi in esecuzione

    /// Etichette dei job caricati con un processo attivo nel dominio dell'utente (`launchctl list`).
    public static func runningLabels() -> Set<String>? {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = ["list"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parseLaunchctlList(String(decoding: data, as: UTF8.self))
    }

    /// Righe `PID  Status  Label`; il PID è "-" se il job non è in esecuzione.
    static func parseLaunchctlList(_ output: String) -> Set<String> {
        var labels: Set<String> = []
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count >= 3, Int(columns[0].trimmingCharacters(in: .whitespaces)) != nil else { continue }
            labels.insert(String(columns[2]))
        }
        return labels
    }
}

/// Trasforma gli elementi scelti in un piano: il plist va nel Cestino (o in quarantena se di sistema).
/// macOS non lo avvierà più dal prossimo accesso; dalla Cronologia si rimette al suo posto.
public enum StartupPlanner {
    public static func plan(disabling items: [StartupItem]) -> ExecutionPlan? {
        let items = items.filter { $0.canDisable }
        guard !items.isEmpty else { return nil }
        let planItems = items.map { item in
            ExecutionItem(
                source: item.plistURL,
                action: .trash,
                sizeInBytes: FileSystem.allocatedSize(of: item.plistURL),
                risk: item.kind == .systemDaemon ? .high : (item.isLeftover ? .safe : .moderate),
                reason: item.isLeftover
                    ? "\(item.title): il programma non esiste più"
                    : "\(item.title): non si avvierà più da solo",
                requiresAdmin: item.requiresAdmin
            )
        }
        return ExecutionPlan(
            module: .startup,
            title: items.count == 1 ? "Disattiva \(items[0].title) all'avvio" : "Disattiva \(items.count) programmi all'avvio",
            detail: items.map(\.label).joined(separator: ", "),
            items: planItems
        )
    }
}
