/// Uprawnienia macOS, których mogą wymagać źródła.
public enum Permission: String, Sendable, Equatable {
    case accessibility, automation, bluetooth, location, fullDiskAccess, calendars, reminders, focus
}

/// Błędy startu źródła, mapowane przez rejestr na `SourceStatus`.
public enum SourceError: Error, Sendable, Equatable {
    case denied(Permission)
    case unavailable(String)
}

/// Stan życia źródła, publikowany w `source.<id>.status`.
public enum SourceStatus: Sendable, Equatable {
    case active
    case idle
    case denied(Permission)
    case unavailable(String)

    public var stateValue: StateValue {
        switch self {
        case .active: "active"
        case .idle: "idle"
        case .denied(let permission): .string("denied:\(permission.rawValue)")
        case .unavailable(let reason): .string("unavailable:\(reason)")
        }
    }
}

/// Źródło zdarzeń systemowych sprowadzone do kluczy stanu.
///
/// Kontrakt:
/// - `start` rejestruje nasłuch i zaczyna wołać `emit` przy zmianach; rzuca `SourceError`
///   (lub inny błąd), gdy nie może działać.
/// - `snapshot` zwraca **kompletny** bieżący stan źródła. Klucze nieobecne w migawce
///   uznawane są za nieistniejące.
/// - `stop` zwalnia wszystkie zasoby systemowe. Musi być idempotentne i bezpieczne także
///   po nieudanym `start` (rejestr woła je po błędzie, żeby źródło mogło posprzątać po
///   częściowym starcie).
public protocol EventSource: Sendable {
    var id: String { get }
    /// Klucze, które źródło dostarcza; wpis zakończony `.*` oznacza prefiks.
    var provides: Set<StateKey> { get }
    var requires: Set<Permission> { get }
    /// Okno scalania szybkich zmian przed zapisem do store. `.zero` = bez opóźnienia.
    var debounce: Duration { get }

    func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws
    func stop() async
    func snapshot() async -> [StateKey: StateValue]
    /// Rejestr podaje tu, jak poprosić go o ponowienie startu. Źródło woła to, gdy przyczyna nieudanego
    /// startu minęła bez udziału rejestru (np. użytkownik odpowiedział na monit o zgodę w tle).
    func setRetryHandler(_ handler: @escaping @Sendable () -> Void)
}

extension EventSource {
    /// Większość źródeł nie ma nic do zgłoszenia.
    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {}
}
