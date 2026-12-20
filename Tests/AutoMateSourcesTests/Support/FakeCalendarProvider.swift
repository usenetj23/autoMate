import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakeCalendarProvider: CalendarEventProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [CalendarEvent]
    private var handler: (@Sendable () -> Void)?
    private var failure: SourceError?
    private var stops = 0
    private var fetches = 0
    private var afterFetchHook: (@Sendable (Int) -> Void)?

    init(_ events: [CalendarEvent] = []) { current = events }

    var stopCount: Int { lock.withLock { stops } }
    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    func setEvents(_ events: [CalendarEvent]) { lock.withLock { current = events } }

    /// Symuluje EKEventStoreChanged / wybudzenie / zmianę zegara.
    func trigger() {
        let handler = lock.withLock { self.handler }
        handler?()
    }

    /// Stan zgody; odmowa ustawiona przez `startError` ma pierwszeństwo.
    var access: CalendarAccess {
        get { lock.withLock { failure == .denied(.calendars) ? .denied : accessState } }
        set { lock.withLock { accessState = newValue } }
    }
    private var accessState = CalendarAccess.granted
    private var requests = 0
    private var requestError: (any Error)?
    private var requestGate: AsyncStream<Void>?
    private let requested = AsyncStream<Void>.makeStream()

    var requestCount: Int { lock.withLock { requests } }

    /// `requestAccess` czeka na zamknięcie strumienia; dopiero wtedy obowiązuje stan `result`.
    func holdRequest(until gate: AsyncStream<Void>) { lock.withLock { requestGate = gate } }
    func failRequest(with error: any Error) { lock.withLock { requestError = error } }

    /// Czeka, aż ktoś poprosi o zgodę.
    func waitForRequest() async {
        var iterator = requested.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func accessStatus() -> CalendarAccess { access }

    func requestAccess() async throws {
        let (gate, error) = lock.withLock {
            requests += 1
            return (requestGate, requestError)
        }
        requested.continuation.yield()
        if let gate { for await _ in gate {} }
        if let failure = startError { throw failure }
        if let error { throw error }
    }

    /// Liczba wywołań `events` od ostatniego `onFetch`.
    var fetchCount: Int { lock.withLock { fetches } }

    /// Hook wołany po wyznaczeniu wyniku `events`, ale przed jego zwróceniem (poza lockiem);
    /// dostaje numer wywołania liczony od 1. Pozwala wstrzymać "wolne" pobranie w teście wyścigu.
    func onFetch(_ hook: @escaping @Sendable (Int) -> Void) {
        lock.withLock {
            fetches = 0
            afterFetchHook = hook
        }
    }

    /// Ostatni zakres zapytany przez `events` (do sprawdzania okna pobierania).
    var lastRange: (from: Date, to: Date)? { lock.withLock { range } }
    private var range: (from: Date, to: Date)?

    func events(from: Date, to: Date) -> [CalendarEvent] {
        let (result, number, hook): ([CalendarEvent], Int, (@Sendable (Int) -> Void)?) = lock.withLock {
            fetches += 1
            range = (from, to)
            return (current.filter { $0.end > from && $0.start < to }, fetches, afterFetchHook)
        }
        hook?(number)
        return result
    }

    var calendarList: [CalendarInfo] = []

    func calendars() -> [CalendarInfo] { calendarList }

    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { handler = onChange } }

    func stop() {
        lock.withLock {
            stops += 1
            handler = nil
        }
    }
}
