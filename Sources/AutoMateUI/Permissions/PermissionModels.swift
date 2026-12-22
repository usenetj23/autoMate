import AutoMateCore
import Foundation

/// Zgoda systemowa, z której korzysta autoMate (lista w zakładce „Uprawnienia”).
public enum AppPermission: String, CaseIterable, Sendable, Identifiable {
    case calendars, reminders, location, bluetooth, accessibility, focus, notifications, fullDiskAccess, automation
    case automationFinder, automationTV, automationMusic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .calendars: L("Kalendarze")
        case .reminders: L("Przypomnienia")
        case .location: L("Lokalizacja")
        case .bluetooth: "Bluetooth"
        case .accessibility: L("Dostępność")
        case .focus: L("Status skupienia")
        case .notifications: L("Powiadomienia")
        case .fullDiskAccess: L("Pełny dostęp do dysku")
        case .automation: L("Automatyzacja (System Events)")
        case .automationFinder: L("Automatyzacja (Finder)")
        case .automationTV: L("Automatyzacja (TV)")
        case .automationMusic: L("Automatyzacja (Muzyka)")
        }
    }

    /// Do czego autoMate tego potrzebuje.
    public var purpose: String {
        switch self {
        case .calendars: L("Wyzwalacz „Kalendarz”: lista kalendarzy, wydarzenia i ich początek lub koniec.")
        case .reminders: L("Wyzwalacz „Przypomnienie”: listy, terminy i ukończenia.")
        case .location: L("Nazwa sieci Wi-Fi, wschód i zachód słońca oraz wyzwalacz „Miejsce”.")
        case .bluetooth: L("Wyzwalacze „Bluetooth” i „Bluetooth w zasięgu” oraz lista urządzeń.")
        case .accessibility: L("Wyzwalacz „Okno”: tytuł okna na wierzchu.")
        case .focus: L("Wyzwalacz „Tryb skupienia”: włączenie i wyłączenie trybu.")
        case .notifications: L("Banery z akcji „Powiadomienie” i przycisk „Wyślij testowe” (tylko w pakiecie .app).")
        case .fullDiskAccess: L("Wyzwalacz „Wiadomość” (odczyt bazy Wiadomości) oraz „Folder” i „Treść pliku” w chronionych miejscach (np. Dokumenty, Pulpit, dyski zewnętrzne).")
        case .automation: L("Akcje AppleScript, które sterują innymi aplikacjami. Przycisk „Zezwól…” wysyła zdarzenie do System Events, dzięki czemu autoMate pojawia się na liście w Ustawieniach.")
        case .automationFinder: L("Skrypty AppleScript sterujące Finderem (np. otwieranie plików, etykiety). Bez zgody z góry monit pojawi się dopiero przy pierwszym użyciu.")
        case .automationTV: L("Akcja „Importuj do TV”. Bez zgody z góry monit pojawi się dopiero przy pierwszym użyciu.")
        case .automationMusic: L("Akcja „Importuj do Muzyki”. Bez zgody z góry monit pojawi się dopiero przy pierwszym użyciu.")
        }
    }

    /// Identyfikator aplikacji, do której autoMate wysyła zdarzenia Apple Events (tylko wiersze „Automatyzacja”).
    public var automationTarget: String? {
        switch self {
        case .automation: "com.apple.systemevents"
        case .automationFinder: "com.apple.finder"
        case .automationTV: "com.apple.TV"
        case .automationMusic: "com.apple.Music"
        default: nil
        }
    }

    /// Nazwa usługi w `tccutil reset`; `nil`, gdy system nie pozwala jej zresetować tym narzędziem
    /// (lokalizację i powiadomienia obsługują osobne usługi systemowe). Sprawdzone na żywo: `tccutil` zwraca błąd
    /// dla nazw `Location`, `Notifications`, `Bluetooth` i `Focus`.
    public var tccService: String? {
        switch self {
        case .calendars: "Calendar"
        case .reminders: "Reminders"
        case .accessibility: "Accessibility"
        case .bluetooth: "BluetoothAlways"
        case .focus: "FocusStatus"
        case .automation, .automationFinder, .automationTV, .automationMusic: "AppleEvents"
        case .location, .notifications: nil
        case .fullDiskAccess: "SystemPolicyAllFiles"
        }
    }

    /// Adres panelu w Ustawieniach systemowych.
    public var settingsURL: URL {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        let anchor: String
        switch self {
        case .calendars: anchor = "Privacy_Calendars"
        case .reminders: anchor = "Privacy_Reminders"
        case .location: anchor = "Privacy_LocationServices"
        case .bluetooth: anchor = "Privacy_Bluetooth"
        case .accessibility: anchor = "Privacy_Accessibility"
        case .focus: anchor = "Privacy_Focus"
        case .automation, .automationFinder, .automationTV, .automationMusic: anchor = "Privacy_Automation"
        case .fullDiskAccess: anchor = "Privacy_AllFiles"
        case .notifications: return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        }
        return URL(string: base + anchor)!
    }
}

public enum PermissionStatus: Equatable, Sendable {
    case granted, denied, notDetermined, restricted
    /// System nie pozwala tego odczytać (Automatyzacja) albo zgoda nie ma sensu poza pakietem .app (Powiadomienia).
    case unknown

    public var label: String {
        switch self {
        case .granted: L("Przyznana")
        case .denied: L("Odmówiona")
        case .notDetermined: L("Jeszcze nie pytano")
        case .restricted: L("Zablokowana przez system")
        case .unknown: L("Nie do sprawdzenia")
        }
    }
}

/// Granica z systemem dla zakładki uprawnień; produkcyjnie `LivePermissionCatalog`.
public protocol PermissionCatalog: Sendable {
    func status(_ permission: AppPermission) async -> PermissionStatus
    /// Wywołuje systemowy monit o zgodę (tylko gdy system jeszcze nie pytał albo, dla Dostępności, zawsze).
    func request(_ permission: AppPermission) async
    /// `tccutil reset`; rzuca z opisem błędu. Tylko dla uprawnień z `tccService`.
    func reset(_ permission: AppPermission) async throws
    func resetAll() async throws
    /// Identyfikator pakietu, którego zgody dotyczą; `nil` poza pakietem .app (goły plik wykonywalny).
    var bundleIdentifier: String? { get }
}

public struct PermissionRow: Identifiable, Equatable, Sendable {
    public let permission: AppPermission
    public var status: PermissionStatus
    public var id: String { permission.id }

    /// Monit ma sens, gdy system jeszcze nie pytał; Dostępność da się poprosić o zgodę także po odmowie (otwiera panel).
    public var canRequest: Bool {
        status == .notDetermined || (permission == .accessibility && status == .denied)
    }

    /// Zgody bez monitu (Pełny dostęp do dysku) i takie, które system już odmówił, ustawia się w Ustawieniach.
    public var needsSettings: Bool { !canRequest && status != .granted }
    public var canReset: Bool { permission.tccService != nil }
}
