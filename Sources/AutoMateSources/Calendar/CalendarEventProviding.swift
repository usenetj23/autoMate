import Foundation
import AutoMateCore

/// Stan zgody na odczyt kalendarzy.
public enum CalendarAccess: Sendable, Equatable { case granted, denied, undetermined }

/// Dostęp do kalendarza za protokołem — jedyny plik dotykający EventKit to
/// `EventKitCalendarProvider`.
public protocol CalendarEventProviding: Sendable {
    /// Bieżący stan zgody, bez monitu.
    func accessStatus() -> CalendarAccess
    /// Pokazuje monit, gdy zgoda jest nieustalona; może czekać dowolnie długo na decyzję użytkownika.
    /// Rzuca `SourceError.denied(.calendars)`, gdy użytkownik odmówił dostępu.
    func requestAccess() async throws
    /// Wydarzenia nachodzące na przedział `[from, to)`.
    func events(from: Date, to: Date) -> [CalendarEvent]
    /// Kalendarze użytkownika (do GUI).
    func calendars() -> [CalendarInfo]
    /// `onChange` wołany przy zmianie magazynu, wybudzeniu, zmianie zegara/strefy/dnia.
    /// Nie może być wołany synchronicznie z `events`.
    func start(onChange: @escaping @Sendable () -> Void)
    /// Idempotentne.
    func stop()
}
