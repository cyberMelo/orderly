import CoreEngine
import SwiftUI

/// Impostazioni di Orderly (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Paperless", systemImage: "doc.text.magnifyingglass") {
                PaperlessSettings()
            }
        }
        .frame(width: 520)
    }
}

private struct PaperlessSettings: View {
    @Environment(AppModel.self) private var appModel
    private var model: PaperlessModel { appModel.paperless }
    @State private var secret = ""

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Invia documenti a Paperless-ngx", isOn: $model.enabled)
                Text("Aggiunge \"Invia a Paperless\" ai PDF e ai documenti in Ordina File (clic destro su un file). Si invia un file alla volta, solo quando lo chiedi tu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Server") {
                TextField("Indirizzo", text: $model.urlText, prompt: Text("http://paperless.local:8000"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                if !model.urlText.isEmpty, PaperlessConfiguration.normalizedBaseURL(model.urlText) == nil {
                    Text("Indirizzo non valido: usa http:// o https:// seguito dal nome o dall'IP del server.")
                        .font(.caption)
                        .foregroundStyle(OrderlyTheme.coral)
                }
                if PaperlessConfiguration.normalizedBaseURL(model.urlText)?.scheme == "http" {
                    Label("Con http:// token e password viaggiano in chiaro nella tua rete. Se puoi, usa https://.", systemImage: "lock.open")
                        .font(.caption)
                        .foregroundStyle(OrderlyTheme.amber)
                }
                Picker("Accesso", selection: $model.authMode) {
                    ForEach(PaperlessModel.AuthMode.allCases) { Text($0.title).tag($0) }
                }
                if model.authMode == .password {
                    TextField("Utente", text: $model.user)
                        .autocorrectionDisabled()
                }
                HStack {
                    SecureField(model.authMode == .token ? "Token" : "Password", text: $secret,
                                prompt: Text(storedSecret ? "Salvato nel Portachiavi" : (model.authMode == .token ? "Da Paperless › Profilo" : "")))
                    Button("Salva") {
                        if model.authMode == .token { model.setToken(secret) } else { model.setPassword(secret) }
                        secret = ""
                    }
                    .disabled(secret.isEmpty || (model.authMode == .password && model.user.isEmpty))
                }
                if storedSecret {
                    Label("Salvato nel Portachiavi del Mac", systemImage: "key.fill")
                        .font(.caption)
                        .foregroundStyle(OrderlyTheme.green)
                }
                HStack {
                    Button("Prova connessione") { Task { await model.testConnection() } }
                        .disabled(model.isTesting)
                    if model.isTesting { ProgressView().controlSize(.small) }
                    if let status = model.connectionStatus {
                        Text(status).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Documenti inviati") {
                TextField("Tag", text: $model.tag, prompt: Text("Nessuno"))
                Text("Aggiunto a ogni documento inviato da Orderly. Se non esiste in Paperless viene creato.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Dopo l'invio", selection: $model.afterUpload) {
                    ForEach(PaperlessModel.AfterUpload.allCases) { Text($0.title).tag($0) }
                }
                Text("Il file va nel Cestino solo dopo che Paperless conferma di averlo archiviato, e si ripristina dalla Cronologia.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private var storedSecret: Bool {
        model.authMode == .token ? model.hasToken : model.hasPassword
    }
}
