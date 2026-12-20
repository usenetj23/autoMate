import Foundation
import AutoMateCore

/// Granica z systemem: powiadamia o wybudzeniu i zmianie zegara lub strefy.
public protocol TimeEnvironmentProviding: Sendable {
    func start(onChange: @escaping @Sendable () -> Void)
    /// Idempotentne.
    func stop()
}

/// Źródło `time.<nazwa>.count`: licznik odpaleń każdego harmonogramu. Licznik, bo moment nie jest stanem:
/// każdy kolejny termin ma dać osobne zdarzenie, a start źródła ani jego restart niczego nie odpala.
/// Bez pollingu: jeden timer na najbliższy termin. Lista harmonogramów jest stała (zmiana = nowe źródło).
public final class TimeSource: EventSource, @unchecked Sendable {
    public let id: String
    public let provides: Set<StateKey>
    public let requires: Set<Permission>
    public let debounce: Duration = .zero

    /// Termin spóźniony o więcej (Mac spał) uznajemy za przegapiony, nie za zwykłe spóźnienie timera.
    private static let tolerance: TimeInterval = 60
    /// Timer i tak budzi się co dobę: zabezpieczenie na wypadek przegapionego powiadomienia o zmianie zegara.
    private static let horizon: TimeInterval = 86_400

    private let schedules: [String: any MomentSchedule]
    /// Sprawdza zgodę przy starcie i rzuca `SourceError`; dostaje sposób na zgłoszenie rejestrowi, że można ponowić start.
    private let gate: (@Sendable (_ retry: @escaping @Sendable () -> Void) throws -> Void)?
    private var retry: (@Sendable () -> Void)?
    private let environment: any TimeEnvironmentProviding
    private let clock: any Clock<Duration>
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    /// Chroni całe `sprawdzenie → emisja → armowanie` (emisja nie blokuje).
    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var counts: [String: Int] = [:]
    private var lastCheck: Date
    private var timer: Task<Void, Never>?
    private var pendingRefresh: Task<Void, Never>?

    /// `id` to pierwszy człon kluczy (`time` albo `sun`). `gate` sprawdza zgodę przy starcie (rzuca `SourceError`).
    public init(
        id: String = "time", schedules: [String: any MomentSchedule], environment: any TimeEnvironmentProviding,
        requires: Set<Permission> = [], gate: (@Sendable (_ retry: @escaping @Sendable () -> Void) throws -> Void)? = nil,
        clock: any Clock<Duration> = ContinuousClock(), calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.id = id
        self.provides = [StateKey("\(id).*")]
        self.requires = requires
        self.gate = gate
        self.schedules = schedules
        self.environment = environment
        self.clock = clock
        self.calendar = calendar
        self.now = now
        self.lastCheck = now()
        self.counts = schedules.mapValues { _ in 0 }
    }

    public static func key(_ name: String, source: String = "time") -> StateKey { StateKey("\(source).\(name).count") }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        try gate?({ [weak self] in self?.retryHandler()?() })
        lock.withLock {
            self.emit = emit
            lastCheck = now()
            arm()
        }
        environment.start { [weak self] in self?.requestRefresh() }
    }

    public func stop() async {
        let pending = lock.withLock {
            emit = nil
            defer { timer = nil }
            return timer
        }
        pending?.cancel()
        environment.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { state }
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { retry = handler }
    }

    private func retryHandler() -> (@Sendable () -> Void)? { lock.withLock { retry } }

    /// Bariera dla testów: czeka na ostatnie odświeżenie zlecone przez środowisko.
    func waitForPendingRefresh() async {
        let task = lock.withLock { pendingRefresh }
        await task?.value
    }

    // MARK: -

    private var state: [StateKey: StateValue] {
        Dictionary(uniqueKeysWithValues: counts.map { (Self.key($0.key, source: id), .int($0.value)) })
    }

    private func requestRefresh() {
        lock.withLock {
            let previous = pendingRefresh
            pendingRefresh = Task { [weak self] in
                await previous?.value
                self?.refresh()
            }
        }
    }

    private func refresh() {
        lock.withLock {
            guard let emit else { return }
            let current = now()
            var changed = false
            if current > lastCheck {
                for (name, schedule) in schedules where isDue(schedule, since: lastCheck, now: current) {
                    counts[name, default: 0] += 1
                    changed = true
                }
            }
            lastCheck = current                          // także po cofnięciu zegara: bez odpalania od nowa
            // Timer przed emisją: termin liczy się od „teraz” tego odświeżenia, a nie od chwili, gdy odbiorca
            // zdąży zareagować (inaczej zegar mógłby uciec, zanim kolejny termin zostanie policzony).
            arm()
            if changed { emit(StateUpdate(set: state)) }
        }
    }

    /// Terminy z `(since, now]`. Jedno odpalenie niezależnie od ich liczby; najnowszy przegapiony odpala tylko z `catchUp`.
    private func isDue(_ schedule: any MomentSchedule, since: Date, now: Date) -> Bool {
        guard let first = schedule.next(after: since, calendar: calendar), first <= now else { return false }
        if schedule.catchUp { return true }
        // Czy jakiś termin wypadł w ostatnich `tolerance` sekundach: pierwszy po (now − tolerance) musi być ≤ now. Jedno
        // wyszukanie zamiast przechodzenia przez wszystkie terminy przespanego okresu (przy „co minutę” i uśpieniu na
        // weekend to były tysiące wywołań Calendar pod blokadą).
        let from = max(since, now.addingTimeInterval(-Self.tolerance - 0.001))
        return schedule.next(after: from, calendar: calendar).map { $0 <= now } ?? false
    }

    /// Wołane pod `lock`. Jeden timer na najbliższy termin.
    private func arm() {
        let current = now()
        let limit = current.addingTimeInterval(Self.horizon)
        let nearest = schedules.values.compactMap { $0.next(after: current, calendar: calendar) }.min() ?? limit
        let target = min(nearest, limit)
        let clock = self.clock
        let fresh = makeTimer(on: clock, delay: .seconds(max(0, target.timeIntervalSince(current))))
        timer?.cancel()
        timer = fresh
    }

    /// Termin liczony synchronicznie, by testy z `ManualClock` były deterministyczne (jak w `Coalescer`).
    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            self?.refresh()
        }
    }
}
