import SwiftUI

/// "Invia a Paperless" per un singolo file. Non compare se l'integrazione è spenta o il formato non è supportato.
struct PaperlessButton: View {
    let file: URL
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let paperless = appModel.paperless
        if paperless.canSend(file) {
            if paperless.sending.contains(file) {
                ProgressView()
                    .controlSize(.small)
                    .help("Invio a Paperless in corso…")
            } else {
                Button {
                    Task { await paperless.send(file, using: appModel) }
                } label: {
                    Image(systemName: "tray.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .help(paperless.afterUpload == .trash ? "Invia a Paperless, poi sposta nel Cestino" : "Invia a Paperless")
                .accessibilityLabel("Invia \(file.lastPathComponent) a Paperless")
            }
        }
    }
}

/// Voce di menu contestuale con la stessa azione.
struct PaperlessMenuItem: View {
    let file: URL
    @Environment(AppModel.self) private var appModel

    var body: some View {
        if appModel.paperless.canSend(file) {
            Button("Invia a Paperless") {
                Task { await appModel.paperless.send(file, using: appModel) }
            }
            .disabled(appModel.paperless.sending.contains(file))
        }
    }
}
