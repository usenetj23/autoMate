import AutoMateCore
import Foundation
import UserNotifications

/// Wysyłanie powiadomień z tożsamością aplikacji (zamiast `osascript`, który działa jako
/// "Edytor skryptów" i bez jego zgody jest po cichu odrzucany przez macOS).
public protocol NotificationPosting: Sendable {
    func post(title: String, body: String?) async throws
}

public struct NotificationDenied: Error, CustomStringConvertible {
    public var description: String {
        L("brak zgody na powiadomienia dla autoMate (Ustawienia systemowe → Powiadomienia)")
    }
}

/// `UNUserNotificationCenter`. Wymaga uruchomienia z pakietu `.app` — w gołym pliku
/// wykonywalnym biblioteka kończy proces wyjątkiem, więc sprawdzaj `isAvailable` przed użyciem.
public final class UserNotificationPoster: NSObject, NotificationPosting, UNUserNotificationCenterDelegate,
    @unchecked Sendable {
    public static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private let center: UNUserNotificationCenter

    public override init() {
        precondition(Self.isAvailable, "UserNotificationPoster wymaga pakietu .app")
        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
    }

    public func post(title: String, body: String?) async throws {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        }
        guard await center.notificationSettings().authorizationStatus == .authorized else {
            throw NotificationDenied()
        }
        let content = UNMutableNotificationContent()
        content.title = title
        if let body { content.body = body }
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Aplikacja agentowa bywa "na wierzchu", a wtedy system domyślnie nie pokazuje banera.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
