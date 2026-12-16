import Foundation
import UserNotifications

/// Notifiche native. Al clic, `onOpen` riceve le informazioni allegate (sezione e Bundle ID).
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    /// Chiamata al clic su una notifica, con il suo `userInfo`.
    var onOpen: (([String: String]) -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    func activate() {
        center.delegate = self
    }

    /// Chiede il permesso una volta; `false` se l'utente lo ha negato.
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// `true` se l'utente ha negato le notifiche (o non le ha ancora consentite dopo la richiesta).
    func isDenied() async -> Bool {
        await center.notificationSettings().authorizationStatus == .denied
    }

    /// Impostazioni di Sistema › Notifiche, sulla pagina di Orderly.
    static var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "local.orderly.app")")!
    }

    func post(title: String, body: String, info: [String: String] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = info
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let raw = response.notification.request.content.userInfo
        let info = raw.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        await MainActor.run { NotificationManager.shared.onOpen?(info) }
    }

    /// Mostra le notifiche anche con Orderly in primo piano.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
