import AppKit
import CoreGraphics
import Foundation
import AutoMateCore

// MARK: - Przyciski myszy

/// Klik, na który czeka wyzwalacz: numer przycisku (0 lewy, 1 prawy, 2 środkowy, dalsze to inne) i dokładny zestaw
/// klawiszy modyfikujących (maska jak w `HotKey`: ⌘ 1, ⇧ 2, ⌥ 4, ⌃ 8; 0 = bez modyfikatorów).
public struct MouseMatch: Hashable, Sendable {
    public var button: Int
    public var modifiers: Int
    public init(button: Int, modifiers: Int = 0) {
        self.button = button
        self.modifiers = modifiers
    }

    public static func mask(from flags: NSEvent.ModifierFlags) -> Int {
        var mask = 0
        if flags.contains(.command) { mask |= HotKey.command }
        if flags.contains(.shift) { mask |= HotKey.shift }
        if flags.contains(.option) { mask |= HotKey.option }
        if flags.contains(.control) { mask |= HotKey.control }
        return mask
    }

    public func matches(button pressed: Int, modifiers held: Int) -> Bool { button == pressed && modifiers == held }
}

public protocol MouseProviding: Sendable {
    /// `onClick` dostaje numer przycisku i maskę modyfikatorów. Rzuca `SourceError`, gdy nasłuchu nie da się założyć.
    func register(onClick: @escaping @Sendable (_ button: Int, _ modifiers: Int) -> Void) throws
    /// Idempotentne.
    func unregister()
}

/// `mouse.<nazwa>.count`: licznik kliknięć pasujących do wyzwalacza. Nie zapisuje położenia ani celu kliknięcia.
public final class MouseSource: EventSource, @unchecked Sendable {
    public let id = "mouse"
    public let provides: Set<StateKey> = ["mouse.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let matches: [String: MouseMatch]
    private let provider: any MouseProviding
    private let lock = NSLock()
    private var counts: [String: Int]

    public static func key(_ name: String) -> StateKey { StateKey("mouse.\(name).count") }

    public init(matches: [String: MouseMatch], provider: any MouseProviding) {
        self.matches = matches
        self.provider = provider
        self.counts = matches.mapValues { _ in 0 }
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        if matches.isEmpty { return }
        try provider.register { [weak self] button, modifiers in
            guard let self else { return }
            for (name, match) in self.matches where match.matches(button: button, modifiers: modifiers) {
                let count = self.lock.withLock { () -> Int in
                    self.counts[name, default: 0] += 1
                    return self.counts[name] ?? 0
                }
                emit(StateUpdate(set: [Self.key(name): .int(count)]))
            }
        }
    }

    public func stop() async { provider.unregister() }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: counts.map { (Self.key($0.key), .int($0.value)) }) }
    }
}

/// Globalny monitor zdarzeń myszy (przyciski nie wymagają zgody na monitorowanie wejścia, w odróżnieniu od klawiszy).
public final class SystemMouseProvider: MouseProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: Any?

    public init() {}

    public func register(onClick: @escaping @Sendable (Int, Int) -> Void) throws {
        unregister()
        let work = { [self] in
            let created = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
                onClick(event.buttonNumber, MouseMatch.mask(from: event.modifierFlags))
            }
            lock.withLock { monitor = created }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        if lock.withLock({ monitor }) == nil { throw SourceError.unavailable(L("nie można nasłuchiwać kliknięć myszy")) }
    }

    public func unregister() {
        let work = { [self] in
            if let old = lock.withLock({ () -> Any? in defer { monitor = nil }; return monitor }) { NSEvent.removeMonitor(old) }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }
}

// MARK: - Bezczynność

public protocol IdleProviding: Sendable {
    /// Sekundy od ostatniego zdarzenia wejścia (klawiatura, mysz).
    func idleSeconds() -> TimeInterval
}

/// `idle.<nazwa>.idle`: czy użytkownik jest bezczynny co najmniej tyle, ile wyznacza próg wyzwalacza.
/// Bez odpytywania, dopóki nic się nie dzieje: timer budzi się dokładnie wtedy, gdy próg mógłby zostać przekroczony.
/// Powrót (koniec bezczynności) system zgłasza tylko przez czas od ostatniego wejścia, więc **wyłącznie w trakcie
/// bezczynności** źródło sprawdza go co `returnPoll` (domyślnie 2 s); wyjątek od zakazu odpytywania, ograniczony do
/// czasu, gdy użytkownik jest bezczynny.
public final class IdleSource: EventSource, @unchecked Sendable {
    public let id = "idle"
    public let provides: Set<StateKey> = ["idle.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let thresholds: [String: Duration]
    private let provider: any IdleProviding
    private let environment: any TimeEnvironmentProviding
    private let clock: any Clock<Duration>
    private let returnPoll: Duration

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var last: [String: Bool] = [:]
    private var timer: Task<Void, Never>?

    public static func key(_ name: String) -> StateKey { StateKey("idle.\(name).idle") }

    public init(
        thresholds: [String: Duration], provider: any IdleProviding, environment: any TimeEnvironmentProviding,
        clock: any Clock<Duration> = ContinuousClock(), returnPoll: Duration = .seconds(2)
    ) {
        self.thresholds = thresholds
        self.provider = provider
        self.environment = environment
        self.clock = clock
        self.returnPoll = returnPoll
    }

    private static func seconds(_ d: Duration) -> TimeInterval {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private func flags() -> [String: Bool] {
        let idle = provider.idleSeconds()
        return thresholds.mapValues { idle >= Self.seconds($0) }
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        if thresholds.isEmpty { return }
        lock.withLock {
            self.emit = emit
            last = flags()
            arm()
        }
        environment.start { [weak self] in self?.evaluate() }
    }

    public func stop() async {
        let pending = lock.withLock { () -> Task<Void, Never>? in defer { emit = nil; timer = nil }; return timer }
        pending?.cancel()
        environment.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        // Stan opublikowany przez źródło (`last`), nie nowy odczyt: `resync` zapisałby inaczej wartość, o której `evaluate`
        // już „wie”, że jest bieżąca, i magazyn zostałby przy niej do następnej zmiany.
        lock.withLock { last.isEmpty ? flags() : last }.reduce(into: [:]) { $0[Self.key($1.key)] = .bool($1.value) }
    }

    private func evaluate() {
        lock.withLock {
            guard let emit else { return }
            let now = flags()
            let changed = now.filter { last[$0.key] != $0.value }
            last = now
            arm()                                         // timer przed emisją: termin liczy się od tej chwili
            if !changed.isEmpty {
                emit(StateUpdate(set: Dictionary(uniqueKeysWithValues: changed.map { (Self.key($0.key), .bool($0.value)) })))
            }
        }
    }

    /// Wołane pod `lock`. Gdy ktoś jest bezczynny: krótki odstęp (wykrycie powrotu). Inaczej: dokładnie do najbliższego
    /// progu, licząc od bieżącej bezczynności.
    private func arm() {
        let idle = provider.idleSeconds()
        let anyIdle = thresholds.values.contains { idle >= Self.seconds($0) }
        let delay: Duration
        if anyIdle {
            delay = returnPoll
        } else {
            let remaining = thresholds.values.map { Self.seconds($0) - idle }.min() ?? 3600
            delay = .seconds(max(1, remaining))
        }
        let clock = self.clock
        let fresh = makeTimer(on: clock, delay: delay)
        timer?.cancel()
        timer = fresh
    }

    /// Termin liczony synchronicznie, by testy z `ManualClock` były deterministyczne (jak w `Coalescer`).
    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            self?.evaluate()
        }
    }
}

public final class SystemIdleProvider: IdleProviding, @unchecked Sendable {
    public init() {}

    public func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}
