import AppKit
import CoreEngine
import Foundation
import Observation

/// Integrazione con Paperless-ngx: impostazioni (UserDefaults + Portachiavi) e invio dei singoli file.
@MainActor
@Observable
final class PaperlessModel {
    enum AuthMode: String, CaseIterable, Identifiable {
        case token, password
        var id: String { rawValue }
        var title: String { self == .token ? "Token API" : "Utente e password" }
    }

    enum AfterUpload: String, CaseIterable, Identifiable {
        case keep, trash
        var id: String { rawValue }
        var title: String { self == .keep ? "Tieni il file sul Mac" : "Sposta il file nel Cestino" }
    }

    private enum Key {
        static let enabled = "paperlessEnabled"
        static let url = "paperlessURL"
        static let authMode = "paperlessAuthMode"
        static let user = "paperlessUser"
        static let tag = "paperlessTag"
        static let afterUpload = "paperlessAfterUpload"
    }

    private let defaults = UserDefaults.standard

    var enabled: Bool { didSet { defaults.set(enabled, forKey: Key.enabled) } }
    var urlText: String { didSet { defaults.set(urlText, forKey: Key.url); connectionStatus = nil } }
    var authMode: AuthMode { didSet { defaults.set(authMode.rawValue, forKey: Key.authMode); connectionStatus = nil } }
    var user: String {
        didSet {
            defaults.set(user, forKey: Key.user)
            hasPassword = KeychainStore.read("password:\(user)") != nil
            connectionStatus = nil
        }
    }
    var tag: String { didSet { defaults.set(tag, forKey: Key.tag) } }
    var afterUpload: AfterUpload { didSet { defaults.set(afterUpload.rawValue, forKey: Key.afterUpload) } }

    /// Il segreto non resta in memoria in chiaro più del necessario: si legge dal Portachiavi quando serve.
    var hasToken: Bool
    var hasPassword: Bool

    var connectionStatus: String?
    var isTesting = false
    /// File in invio (per mostrare l'avanzamento sulla riga).
    var sending: Set<URL> = []

    init() {
        enabled = defaults.bool(forKey: Key.enabled)
        urlText = defaults.string(forKey: Key.url) ?? ""
        authMode = AuthMode(rawValue: defaults.string(forKey: Key.authMode) ?? "") ?? .token
        user = defaults.string(forKey: Key.user) ?? ""
        tag = defaults.string(forKey: Key.tag) ?? "Da Orderly"
        afterUpload = AfterUpload(rawValue: defaults.string(forKey: Key.afterUpload) ?? "") ?? .keep
        hasToken = KeychainStore.read("token") != nil
        hasPassword = KeychainStore.read("password:\(defaults.string(forKey: Key.user) ?? "")") != nil
    }

    func setToken(_ token: String) {
        KeychainStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: "token")
        hasToken = KeychainStore.read("token") != nil
        connectionStatus = nil
    }

    func setPassword(_ password: String) {
        KeychainStore.save(password, for: "password:\(user)")
        hasPassword = KeychainStore.read("password:\(user)") != nil
        connectionStatus = nil
    }

    /// Pronta all'uso: attiva e configurata.
    /// Non legge il Portachiavi: si usa a ogni riga della lista.
    var isReady: Bool {
        guard enabled, PaperlessConfiguration.normalizedBaseURL(urlText) != nil else { return false }
        return authMode == .token ? hasToken : (!user.isEmpty && hasPassword)
    }

    func configuration() -> PaperlessConfiguration? {
        guard let url = PaperlessConfiguration.normalizedBaseURL(urlText) else { return nil }
        let auth: PaperlessAuth
        switch authMode {
        case .token:
            guard let token = KeychainStore.read("token"), !token.isEmpty else { return nil }
            auth = .token(token)
        case .password:
            guard !user.isEmpty, let password = KeychainStore.read("password:\(user)") else { return nil }
            auth = .basic(user: user, password: password)
        }
        return PaperlessConfiguration(baseURL: url, auth: auth, tagName: tag)
    }

    func canSend(_ url: URL) -> Bool { isReady && PaperlessClient.canSend(url) }

    func testConnection() async {
        guard let configuration = configuration() else {
            connectionStatus = "Completa indirizzo e credenziali."
            return
        }
        isTesting = true
        defer { isTesting = false }
        do {
            let count = try await PaperlessClient(configuration: configuration).testConnection()
            connectionStatus = "Connesso: \(count) documenti in archivio."
        } catch {
            connectionStatus = error.localizedDescription
        }
    }

    /// Invia un file. Se l'utente lo ha scelto, dopo l'archiviazione confermata il file va nel Cestino
    /// (registrato nella Cronologia, quindi ripristinabile).
    func send(_ file: URL, using appModel: AppModel) async {
        guard let configuration = configuration(), !sending.contains(file) else { return }
        sending.insert(file)
        defer { sending.remove(file) }
        do {
            _ = try await PaperlessClient(configuration: configuration).send(file)
            if afterUpload == .trash {
                let item = ExecutionItem(source: file, action: .trash, sizeInBytes: FileSystem.allocatedSize(of: file),
                                         risk: .safe, reason: "Archiviato in Paperless")
                let plan = ExecutionPlan(module: .manual, title: "Inviato a Paperless: \(file.lastPathComponent)",
                                         detail: "Archiviato in Paperless, copia locale nel Cestino", items: [item])
                let result = await appModel.execute(plan, quiet: true)
                appModel.organizer.scan()
                if result?.succeeded == 1 {
                    appModel.toast = "Archiviato in Paperless, \(file.lastPathComponent) è nel Cestino"
                } else {
                    appModel.lastError = "\(file.lastPathComponent) è archiviato in Paperless, ma non sono riuscito a spostarlo nel Cestino: \(result?.failures.first?.message ?? "errore sconosciuto")"
                }
            } else {
                appModel.toast = "Archiviato in Paperless: \(file.lastPathComponent)"
            }
        } catch {
            appModel.lastError = "\(file.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
