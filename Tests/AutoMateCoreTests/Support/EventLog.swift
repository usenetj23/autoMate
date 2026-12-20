import Foundation

/// Bezpieczny wątkowo dziennik zdarzeń do sprawdzania kolejności w testach.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ entry: String) { lock.withLock { items.append(entry) } }
    var entries: [String] { lock.withLock { items } }
}
