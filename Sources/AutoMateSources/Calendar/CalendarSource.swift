import Foundation
import AutoMateCore

/// Źródło `calendar.*`: `calendar.busy` oraz nazwane dopasowania `calendar.match.<name>.*`
/// (`active`, `titles`, `location`, `end`, opcjonalnie `upcoming`).
///
/// Bez pollingu: jeden timer budzi się na najbliższej granicy (start, koniec, start − lead);
/// poza tym przeliczenie wymuszają zmiany magazynu zgłaszane przez dostawcę. Gdy nic się nie
/// zbliża, timer odświeża stan co `horizon`.
public final class CalendarSource: EventSource, @unchecked Sendable {
    /// Powód w `source.calendar.status`, gdy użytkownik jeszcze nie odpowiedział na monit o zgodę.
    public static let awaitingAccessReason = L("oczekiwanie na zgodę")

    public let id = "calendar"
    public let provides: Set<StateKey> = ["calendar.*"]
    public let requires: Set<Permission> = [.calendars]
    public let debounce: Duration

    private let provider: any CalendarEventProviding
    private let matchers: [CalendarMatcher]
    private let filter: CalendarFilter
    private let horizon: Duration
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    /// Chroni `emit`, `timer`, `refreshQueued` i stan prośby o zgodę. Nigdy nie jest trzymany podczas pobierania.
    private let lock = NSLock()
    /// Serializuje całe `pobranie → emisja → armowanie`, żeby wolniejsze odświeżenie ze starymi
    /// danymi nie wyemitowało się po nowszym. Wolno go trzymać podczas `emit` (nie blokuje).
    private let refreshLock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var timer: Task<Void, Never>?
    private var refreshQueued = false
    private var retry: (@Sendable () -> Void)?
    private var accessRequested = false
    private var accessRequestError: String?

    public init(
        provider: any CalendarEventProviding,
        matchers: [CalendarMatcher] = [],
        filter: CalendarFilter = .default,
        horizon: Duration = .seconds(24 * 3600),
        debounce: Duration = .seconds(1),
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        precondition(
            Set(matchers.map(\.name)).count == matchers.count,
            L("Nazwy dopasowań kalendarza muszą być unikalne"))
        self.provider = provider
        self.matchers = matchers
        self.filter = filter
        self.horizon = horizon
        self.debounce = debounce
        self.clock = clock
        self.now = now
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { retry = handler }
    }

    /// Nie czeka na decyzję użytkownika: monit może wisieć dowolnie długo, a start idzie łańcuchem rejestru
    /// i demona, więc wstrzymałby wszystkie inne źródła, silniki i przeładowania.
    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        switch provider.accessStatus() {
        case .granted: break
        case .denied: throw SourceError.denied(.calendars)
        case .undetermined:
            requestAccessInBackground()
            let failure = lock.withLock { accessRequestError }
            throw SourceError.unavailable(failure ?? Self.awaitingAccessReason)
        }
        lock.withLock { self.emit = emit }
        provider.start { [weak self] in self?.requestRefresh() }
        refreshLock.withLock { arm(next: evaluate().next) }
    }

    /// Idempotentne; bezpieczne także po nieudanym `start`.
    public func stop() async {
        let pending = lock.withLock {
            emit = nil
            defer { timer = nil }
            return timer
        }
        pending?.cancel()
        provider.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        evaluate().state
    }

    // MARK: -

    /// Monit raz na instancję źródła; po odpowiedzi rejestr ponawia start. Ponowienie przy stanie nadal
    /// nieustalonym nie prosi drugi raz, więc pętli nie ma.
    private func requestAccessInBackground() {
        let shouldRequest = lock.withLock {
            defer { accessRequested = true }
            return !accessRequested
        }
        guard shouldRequest else { return }
        let provider = self.provider
        Task { [weak self] in
            var failure: String?
            do {
                try await provider.requestAccess()
            } catch let error as SourceError where error == .denied(.calendars) {
                // Stan odmowy odczyta kolejny start.
            } catch {
                failure = L("nie udało się poprosić o zgodę: \(error.localizedDescription)")
            }
            self?.accessRequestFinished(failure: failure)
        }
    }

    private func accessRequestFinished(failure: String?) {
        let retry = lock.withLock {
            accessRequestError = failure
            return self.retry
        }
        retry?()
    }

    private func evaluate() -> (state: [StateKey: StateValue], next: Date?) {
        let current = now()
        // Okno obejmuje też `lead`: `start − lead` wydarzenia tuż za horyzontem musi trafić do timera.
        // Przesunięcia (tylko dla `events`): dodatni `endOffset` wymaga wydarzeń zakończonych
        // niedawno (cofamy początek okna), ujemny `startOffset` wydłuża zasięg w przód.
        let publishing = matchers.filter(\.publishesEvents)
        let back = publishing.map { max(0, $0.endOffset.seconds) }.max() ?? 0
        let ahead = publishing.map { max(0, -$0.startOffset.seconds) }.max() ?? 0
        let reach = horizon.seconds + (matchers.compactMap(\.lead).map(\.seconds).max() ?? 0) + ahead
        let events = provider.events(
            from: current.addingTimeInterval(-back), to: current.addingTimeInterval(reach))
        return (
            CalendarEvaluator.state(events: events, matchers: matchers, filter: filter, now: current),
            CalendarEvaluator.nextBoundary(events: events, matchers: matchers, filter: filter, now: current)
        )
    }

    /// Wywoływane z wątków dostawcy: nie wykonuje pracy na wątku nadawcy, a seria powiadomień
    /// (np. synchronizacja iCloud/Exchange) zbiega się w jedno oczekujące odświeżenie.
    private func requestRefresh() {
        let schedule = lock.withLock { () -> Bool in
            guard emit != nil, !refreshQueued else { return false }
            refreshQueued = true
            return true
        }
        guard schedule else { return }
        Task { [weak self] in self?.refresh() }
    }

    private func refresh() {
        refreshLock.withLock {
            // Flaga czyszczona przed pobraniem: powiadomienie w trakcie pobierania zaplanuje kolejne.
            guard let emit = lock.withLock({ refreshQueued = false; return self.emit }) else { return }
            let result = evaluate()
            let missing = CalendarEvaluator.allKeys(matchers: matchers).subtracting(result.state.keys)
            emit(StateUpdate(set: result.state, removing: missing))
            arm(next: result.next)
        }
    }

    /// Ustawia jeden timer na najbliższej granicy (lub na końcu horyzontu).
    private func arm(next: Date?) {
        let current = now()
        let limit = current.addingTimeInterval(horizon.seconds)
        let target = min(next ?? limit, limit)
        let delay = Duration.seconds(max(0, target.timeIntervalSince(current)))
        let clock = self.clock
        let fresh = makeTimer(on: clock, delay: delay)
        let replaced: Task<Void, Never>? = lock.withLock {
            guard emit != nil else { return fresh }      // zatrzymane w międzyczasie
            defer { timer = fresh }
            return timer
        }
        replaced?.cancel()
    }

    /// Termin liczony synchronicznie (przed utworzeniem taska), by testy z `ManualClock`
    /// były deterministyczne — tak samo jak w `Coalescer`.
    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never>
    where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            self?.refresh()
        }
    }
}
