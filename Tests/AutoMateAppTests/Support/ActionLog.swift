import Foundation
import AutoMateRules

/// Atrapa wykonawcy akcji: zapisuje "reguła>etykieta" w kolejności wykonania.
final class ActionLog: ActionRunning, ActionExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private let ticks: AsyncStream<Void>
    private let tick: AsyncStream<Void>.Continuation
    private var gates: [String: AsyncStream<Void>] = [:]

    init() { (ticks, tick) = AsyncStream<Void>.makeStream() }

    var entries: [String] { lock.withLock { items } }

    func run(_ action: ActionSpec, forRule rule: String) async { record(action, rule) }

    /// Najbliższa akcja tej reguły (jedna) zostaje zapisana, ale kończy się dopiero po zamknięciu strumienia.
    /// Odnotowuje `<reguła>>anulowana`, gdy jej zadanie zostanie anulowane, i `<reguła>>koniec` przy końcu.
    func block(_ rule: String, until gate: AsyncStream<Void>) { lock.withLock { gates[rule] = gate } }

    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome {
        record(action, rule)
        if let gate = lock.withLock({ gates.removeValue(forKey: rule) }) {
            await withTaskCancellationHandler {
                for await _ in gate {}
            } onCancel: {
                self.note("\(rule)>anulowana")
            }
            note("\(rule)>koniec")
        }
        return .success
    }

    private func note(_ entry: String) {
        lock.withLock { items.append(entry) }
        tick.yield()
    }

    private func record(_ action: ActionSpec, _ rule: String) {
        let label: String
        switch action {
        case .shortcut(let name, _): label = name
        case .appleScript(let source): label = "as:\(source)"
        case .notification(let title, _): label = "notify:\(title)"
        case .intermezzo(let path): label = "im:\(path)"
        case .engf(let command): label = "engf:\(command)"
        case .speak(let text, _, _): label = "say:\(text)"
        }
        lock.withLock { items.append("\(rule)>\(label)") }
        tick.yield()
    }

    /// Czeka (bez pollingu) aż warunek na zapisach będzie spełniony.
    func wait(until predicate: @Sendable ([String]) -> Bool) async {
        var iterator = ticks.makeAsyncIterator()
        while !predicate(entries) { guard await iterator.next() != nil else { return } }
    }
}
