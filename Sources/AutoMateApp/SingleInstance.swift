import AppKit
import Foundation

/// Wykrywanie drugiej instancji tej samej aplikacji.
public enum SingleInstance {
    /// Druga instancja wysyła to przez `DistributedNotificationCenter`, a działająca pokazuje okno.
    public static let showWindowNotification = Notification.Name("pl.automate.showWindow")

    public static func otherInstanceRunning(bundleID: String, currentPID: pid_t) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != currentPID }
    }
}
