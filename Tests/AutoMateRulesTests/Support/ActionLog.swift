import Foundation
@testable import AutoMateRules

/// Atrapa wykonawcy akcji: zapisuje "reguła>etykieta" w kolejności wykonania.
final class ActionLog: ActionRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private let ticks: AsyncStream<Void>
    private let tick: AsyncStream<Void>.Continuation
    private var blocked: Set<String> = []

    init() { (ticks, tick) = AsyncStream<Void>.makeStream() }

    var entries: [String] { lock.withLock { items } }

    func run(_ action: ActionSpec, forRule rule: String) async {
        let label: String
        switch action {
        case .shortcut(let name, _): label = name
        case .appleScript(let source): label = "as:\(source)"
        case .notification(let title, _): label = "notify:\(title)"
        case .intermezzo(let path): label = "im:\(path)"
        case .engf(let command): label = "engf:\(command)"
        case .speak(let text, _, _): label = "say:\(text)"
        }
        let holds = lock.withLock {
            items.append("\(rule)>\(label)")
            return blocked.contains(label)
        }
        tick.yield()
        guard holds else { return }
        // Akcja wisi do anulowania swojego zadania i wtedy to odnotowuje.
        let (gate, open) = AsyncStream<Void>.makeStream()
        await withTaskCancellationHandler {
            for await _ in gate {}
        } onCancel: {
            open.finish()
        }
        lock.withLock { items.append("\(rule)>\(label):anulowana") }
        tick.yield()
    }

    /// Akcja o tej etykiecie wisi aż do anulowania jej zadania.
    func hold(_ label: String) { lock.withLock { _ = blocked.insert(label) } }

    /// Czeka (bez pollingu) aż warunek na zapisach będzie spełniony.
    func wait(until predicate: @Sendable ([String]) -> Bool) async {
        var iterator = ticks.makeAsyncIterator()
        while !predicate(entries) { guard await iterator.next() != nil else { return } }
    }
}
