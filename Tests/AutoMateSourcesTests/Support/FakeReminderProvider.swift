import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakeReminderProvider: ReminderProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var batch: ReminderBatch?
    private var handler: (@Sendable () -> Void)?
    private var state = CalendarAccess.granted
    private var fetches = 0
    private var stops = 0
    private var requests = 0
    private var known: Set<String> = []
    private var gates: [Int: AsyncStream<Void>] = [:]
    private let fetched = AsyncStream<Int>.makeStream()

    init(open: [ReminderItem] = [], completed: [ReminderItem] = []) {
        batch = ReminderBatch(open: open, completed: completed)
    }

    var stopCount: Int { lock.withLock { stops } }
    var requestCount: Int { lock.withLock { requests } }
    var lastKnownOpen: Set<String> { lock.withLock { known } }
    var access: CalendarAccess {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }

    func set(open: [ReminderItem] = [], completed: [ReminderItem] = []) {
        lock.withLock { batch = ReminderBatch(open: open, completed: completed) }
    }
    func failFetches() { lock.withLock { batch = nil } }
    func trigger() { lock.withLock { handler }?() }
    /// Pobranie o tym numerze (od 1) wyznacza wynik od razu, ale zwraca go dopiero po zamknięciu strumienia.
    func hold(fetch number: Int, until gate: AsyncStream<Void>) { lock.withLock { gates[number] = gate } }
    func waitForFetch(_ number: Int) async {
        for await current in fetched.stream where current >= number { return }
    }

    func accessStatus() -> CalendarAccess { access }
    func requestAccess() async throws { lock.withLock { requests += 1; state = .granted } }
    func lists() -> [CalendarInfo] { [] }

    func fetch(completedSince: Date, knownOpen: Set<String>) async -> ReminderBatch? {
        let (result, number, gate) = lock.withLock {
            fetches += 1
            known = knownOpen
            return (batch, fetches, gates[fetches])
        }
        fetched.continuation.yield(number)
        if let gate { for await _ in gate {} }
        return result
    }

    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { handler = onChange } }
    func stop() { lock.withLock { stops += 1; handler = nil } }
}
