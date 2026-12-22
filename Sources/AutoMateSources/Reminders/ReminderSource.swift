import Foundation
import AutoMateCore

/// Źródło `reminders.<nazwa>.due` i `reminders.<nazwa>.completed` (zbiory `ReminderElement`).
///
/// Bez odpytywania: odczyt po zmianie magazynu (także po synchronizacji z telefonu) i jeden timer na najbliższy termin.
/// Odczyt jest asynchroniczny, więc każdy dostaje numer, a wynik starszy od już przyjętego jest pomijany.
public final class ReminderSource: EventSource, @unchecked Sendable {
    /// Ponowienie po nieudanym odczycie.
    static let retryDelay: Duration = .seconds(60)
    private static let horizon: TimeInterval = 86_400

    public let id = "reminders"
    public let provides: Set<StateKey> = ["reminders.*"]
    public let requires: Set<Permission> = [.reminders]
    public let debounce: Duration

    private let provider: any ReminderProviding
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let emptyMemory: ReminderMemory

    private let lock = NSLock()
    private var memory: ReminderMemory
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var timer: Task<Void, Never>?
    private var refreshQueued = false
    private var startedFetches = 0
    private var acceptedFetch = 0
    private var retry: (@Sendable () -> Void)?
    private var accessRequested = false
    private var accessRequestError: String?

    public init(
        provider: any ReminderProviding, matches: [ReminderMatch], debounce: Duration = .seconds(1),
        clock: any Clock<Duration> = ContinuousClock(), calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.provider = provider
        self.debounce = debounce
        self.clock = clock
        self.now = now
        emptyMemory = ReminderMemory(matches: matches, calendar: calendar)
        memory = emptyMemory
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { retry = handler }
    }

    /// Nie czeka na odpowiedź na monit (jak `CalendarSource`). Pierwszy odczyt robi `snapshot()`, wołany przez rejestr zaraz po starcie.
    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        switch provider.accessStatus() {
        case .granted: break
        case .denied: throw SourceError.denied(.reminders)
        case .undetermined:
            requestAccessInBackground()
            throw SourceError.unavailable(lock.withLock { accessRequestError } ?? CalendarSource.awaitingAccessReason)
        }
        lock.withLock {
            self.emit = emit
            memory = emptyMemory
            acceptedFetch = startedFetches                // odczyty z poprzedniej sesji już się nie liczą
        }
        provider.start { [weak self] in self?.requestRefresh() }
    }

    public func stop() async {
        let pending = lock.withLock {
            emit = nil
            defer { timer = nil }
            return timer
        }
        pending?.cancel()
        provider.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] { await refresh() }

    // MARK: -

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
            } catch let error as SourceError where error == .denied(.reminders) {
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

    /// Seria powiadomień z synchronizacji zbiega się w jeden oczekujący odczyt.
    private func requestRefresh() {
        let schedule = lock.withLock { () -> Bool in
            guard emit != nil, !refreshQueued else { return false }
            refreshQueued = true
            return true
        }
        guard schedule else { return }
        Task { [weak self] in _ = await self?.refresh() }
    }

    @discardableResult
    private func refresh() async -> [StateKey: StateValue] {
        let (number, known) = lock.withLock {
            refreshQueued = false                         // zmiana w trakcie odczytu zaplanuje kolejny
            startedFetches += 1
            return (startedFetches, memory.openIDs)
        }
        let batch = await provider.fetch(completedSince: now().addingTimeInterval(-ReminderMemory.lookback), knownOpen: known)
        // Emisja pod blokadą: kolejność emisji jest wtedy taka jak kolejność przyjętych odczytów (`emit` nie blokuje).
        return lock.withLock {
            let current = now()
            if let batch, number > acceptedFetch {
                acceptedFetch = number
                memory = memory.merging(batch, now: current)
            }
            let state = memory.state
            guard let emit else { return state }
            if !state.isEmpty { emit(StateUpdate(set: state)) }
            arm(now: current, failed: batch == nil)
            return state
        }
    }

    /// Wołane pod `lock`.
    private func arm(now current: Date, failed: Bool) {
        let limit = failed ? Self.retryDelay.seconds : Self.horizon
        let untilDue = memory.nextDue(after: current)?.timeIntervalSince(current) ?? limit
        let previous = timer
        let clock = self.clock
        timer = makeTimer(on: clock, delay: .seconds(min(untilDue, limit)))
        previous?.cancel()
    }

    /// Termin liczony synchronicznie, przed utworzeniem taska (jak w `Coalescer`).
    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            await self?.refresh()
        }
    }
}
