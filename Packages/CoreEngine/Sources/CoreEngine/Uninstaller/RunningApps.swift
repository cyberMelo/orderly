import AppKit
import Foundation

/// Rileva e chiude le app in esecuzione prima della disinstallazione.
@MainActor
public enum RunningApps {
    public static func isRunning(bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// Chiede all'app di chiudersi in modo pulito e attende fino a `timeout`.
    /// Restituisce `true` se alla fine non è più in esecuzione.
    public static func quit(bundleIdentifier: String, timeout: Duration = .seconds(10)) async -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        guard !running.isEmpty else { return true }
        running.forEach { $0.terminate() }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if !isRunning(bundleIdentifier: bundleIdentifier) { return true }
        }
        return false
    }
}
