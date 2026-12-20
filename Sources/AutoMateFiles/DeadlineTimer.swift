import Foundation
import AutoMateSources

/// Jeden timer na jeden termin: silnik reguł plikowych ustawia go na najbliższy moment zmiany warunku wiekowego w całym zbiorze
/// plików (`ConditionEvaluator.nextTransition`), a po jego upływie ocenia reguły od nowa i ustawia następny termin. Zamiast
/// odpytywania folderów jest więc jedno uśpione zadanie.
///
/// Termin liczony jest synchronicznie w chwili ustawienia (jak w `Coalescer` i `TimeSource`), więc testy z `ManualClock` są
/// deterministyczne. Zegar ścienny i `ContinuousClock` mogą się rozjechać (zmiana czasu, strefy), więc timer budzi się też
/// po sygnale środowiska (wybudzenie, zmiana zegara) i co najwyżej raz na `horizon`, a po każdym wybudzeniu sprawdza, czy termin
/// faktycznie minął: za wczesne wybudzenie tylko uzbraja timer ponownie.
public final class DeadlineTimer: @unchecked Sendable {
    /// Najdłuższe jednorazowe uśpienie: zabezpieczenie na wypadek przegapionego sygnału o zmianie zegara.
    public static let horizon: TimeInterval = 86_400

    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let environment: any TimeEnvironmentProviding
    private let onDue: @Sendable () -> Void

    private let lock = NSLock()
    private var deadline: Date?
    private var timer: Task<Void, Never>?
    private var running = false

    public init(
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = { Date() },
        environment: any TimeEnvironmentProviding, onDue: @escaping @Sendable () -> Void
    ) {
        self.clock = clock
        self.now = now
        self.environment = environment
        self.onDue = onDue
    }

    /// Termin, na który czeka timer (do testów i diagnostyki).
    public var currentDeadline: Date? { lock.withLock { deadline } }

    public func start() {
        lock.withLock {
            running = true
            arm()
        }
        environment.start { [weak self] in self?.environmentChanged() }
    }

    /// Zatrzymuje timer, ale pamięta termin: kolejne `start()` uzbraja go ponownie.
    public func stop() {
        environment.stop()
        lock.withLock {
            running = false
            timer?.cancel()
            timer = nil
        }
    }

    /// Ustawia (albo, dla `nil`, kasuje) termin. Termin z przeszłości odpala `onDue` jak najszybciej, ale nigdy synchronicznie.
    public func setDeadline(_ date: Date?) {
        lock.withLock {
            if date == deadline, timer != nil || !running { return }
            deadline = date
            arm()
        }
    }

    private func environmentChanged() {
        lock.withLock { arm() }
    }

    /// Wołane pod `lock`.
    private func arm() {
        timer?.cancel()
        timer = nil
        guard running, let deadline else { return }
        let delay = min(max(0, deadline.timeIntervalSince(now())), Self.horizon)
        let clock = self.clock
        timer = makeTimer(on: clock, delay: .seconds(delay))
    }

    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never> where C.Duration == Duration {
        let wake = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: wake, tolerance: nil) } catch { return }
            self?.wokeUp()
        }
    }

    private func wokeUp() {
        let due = lock.withLock { () -> Bool in
            guard running, let deadline else { return false }
            if now() < deadline {
                arm()                                  // za wcześnie (horyzont, rozjazd zegarów): czekamy dalej
                return false
            }
            self.deadline = nil
            timer = nil
            return true
        }
        if due { onDue() }
    }
}
