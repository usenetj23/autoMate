import Foundation
import AutoMateRules

/// Atrapa wykonawcy: zapisuje "wyzwalacz>etykieta" w kolejności wykonania i zwraca wynik
/// ustawiony dla danego wyzwalacza (domyślnie `.success`).
final class FakeExecutor: ActionExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private var outcomes: [String: ActionOutcome] = [:]
    private var gates: [String: AsyncStream<Void>] = [:]
    private let ticks: AsyncStream<Void>
    private let tick: AsyncStream<Void>.Continuation

    init() { (ticks, tick) = AsyncStream<Void>.makeStream() }

    var entries: [String] { lock.withLock { items } }

    func fail(_ rule: String, with message: String) {
        lock.withLock { outcomes[rule] = .failure(message) }
    }

    /// Akcja wyzwalacza zostaje zapisana, ale kończy się dopiero po zamknięciu strumienia `gate`.
    func block(_ rule: String, until gate: AsyncStream<Void>) {
        lock.withLock { gates[rule] = gate }
    }

    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome {
        let label: String
        switch action {
        case .shortcut(let name, let input): label = "sc:\(name):\(input ?? "-")"
        case .appleScript(let source): label = "as:\(source)"
        case .notification(let title, let body): label = "notify:\(title)|\(body ?? "-")"
        case .intermezzo(let path): label = "im:\(path)"
        case .engf(let path): label = "engf:\(path)"
        case .speak(let text, let voice, let device): label = "say:\(text)|\(voice ?? "-")|\(device ?? "-")"
        }
        let (outcome, gate) = lock.withLock {
            items.append("\(rule)>\(label)")
            return (outcomes[rule] ?? .success, gates[rule])
        }
        tick.yield()
        if let gate {
            await withTaskCancellationHandler {
                for await _ in gate {}
            } onCancel: {
                self.noteCancelled(rule)
            }
        }
        return outcome
    }

    private func noteCancelled(_ rule: String) {
        lock.withLock { items.append("\(rule)>anulowana") }
        tick.yield()
    }

    /// Czeka (bez pollingu) aż warunek na zapisach będzie spełniony.
    func wait(until predicate: @Sendable ([String]) -> Bool) async {
        var iterator = ticks.makeAsyncIterator()
        while !predicate(entries) { guard await iterator.next() != nil else { return } }
    }
}

/// Wartość sterowana z testu (np. `now`, `isLocked`), czytana przez silnik z dowolnego wątku.
final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    var current: Value {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Zegar, który notuje każde uśpienie i wraca natychmiast.
final class RecordingClock: Clock, @unchecked Sendable {
    typealias Instant = ManualClock.Instant
    let sleeps = Box(0)
    var now: Instant { Instant(offset: .zero) }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws { sleeps.current += 1 }
}
