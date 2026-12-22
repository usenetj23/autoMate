import Foundation
import AutoMateCore

/// Dostęp do Przypomnień za protokołem; jedyna implementacja dotykająca EventKit to `EventKitReminderProvider`.
public protocol ReminderProviding: Sendable {
    /// Bieżący stan zgody, bez monitu.
    func accessStatus() -> CalendarAccess
    /// Pokazuje monit, gdy zgoda jest nieustalona. Rzuca `SourceError.denied(.reminders)` po odmowie.
    func requestAccess() async throws
    /// Nieukończone przypomnienia i te ukończone od `completedSince`. `knownOpen` to identyfikatory poprzednio nieukończonych:
    /// brakujące w obu listach trzeba sprawdzić osobno, bo ukończone w innym kliencie mogą nie mieć daty. `nil` = odczyt się nie udał.
    func fetch(completedSince: Date, knownOpen: Set<String>) async -> ReminderBatch?
    /// Listy przypomnień (do GUI).
    func lists() -> [CalendarInfo]
    /// `onChange` przy zmianie magazynu, wybudzeniu oraz zmianie zegara, strefy lub dnia.
    func start(onChange: @escaping @Sendable () -> Void)
    /// Idempotentne.
    func stop()
}
