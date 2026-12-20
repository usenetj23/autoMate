import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class Now: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private final class FakeEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { handler = onChange } }
    func stop() { lock.withLock { handler = nil } }
    func fire() { lock.withLock { handler }?() }
}

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func at(_ hour: Int, _ minute: Int, second: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: hour, minute: minute, second: second))!
}

private let key: StateKey = "time.a.count"

@Suite(.timeLimit(.minutes(1))) struct TimeSourceTests {
    private func source(
        _ schedule: TimeSchedule, now: Now, clock: ManualClock, environment: FakeEnvironment = FakeEnvironment()
    ) -> TimeSource {
        TimeSource(
            schedules: ["a": schedule], environment: environment, clock: clock, calendar: utc,
            now: { now.date })
    }

    /// Strumień update'ów, na który test czeka bez `sleep`.
    private func updates() -> (stream: AsyncStream<StateUpdate>, emit: @Sendable (StateUpdate) -> Void) {
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        return (stream, { continuation.yield($0) })
    }

    @Test func snapshotStartsAtZero() async {
        let s = source(TimeSchedule(unit: .daily, hour: 9), now: Now(at(8, 0)), clock: ManualClock())
        #expect(await s.snapshot()[key] == .int(0))
    }

    @Test func firesAtMomentAndRearms() async throws {
        let now = Now(at(8, 59)), clock = ManualClock()
        let s = source(TimeSchedule(unit: .hours, every: 1), now: now, clock: clock)
        let (stream, emit) = updates()
        try await s.start(emit: emit)
        var iterator = stream.makeAsyncIterator()

        now.advance(60)
        clock.advance(by: .seconds(60))
        #expect(await iterator.next()?.values[key] == .int(1))

        now.advance(3600)
        clock.advance(by: .seconds(3600))
        #expect(await iterator.next()?.values[key] == .int(2))
        await s.stop()
    }

    @Test func missedMomentSkippedWithoutCatchUp() async throws {
        let now = Now(at(8, 59)), clock = ManualClock(), environment = FakeEnvironment()
        let s = source(TimeSchedule(unit: .daily, hour: 9), now: now, clock: clock, environment: environment)
        let (stream, emit) = updates()
        try await s.start(emit: emit)

        now.advance(3600)                  // Mac spał: wybudzenie o 9:59
        environment.fire()
        await s.waitForPendingRefresh()
        #expect(await s.snapshot()[key] == .int(0))

        // Kontrola: kolejny termin nadal działa.
        now.advance(23 * 3600 + 60)
        clock.advance(by: .seconds(23 * 3600 + 60))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.values[key] == .int(1))
        await s.stop()
    }

    @Test func missedMomentFiresOnceWithCatchUp() async throws {
        let now = Now(at(8, 59)), clock = ManualClock(), environment = FakeEnvironment()
        let schedule = TimeSchedule(unit: .minutes, every: 10, catchUp: true)
        let s = source(schedule, now: now, clock: clock, environment: environment)
        let (stream, emit) = updates()
        try await s.start(emit: emit)

        now.advance(3 * 3600)              // przegapionych wiele terminów: jedno odpalenie
        environment.fire()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.values[key] == .int(1))
        await s.waitForPendingRefresh()
        #expect(await s.snapshot()[key] == .int(1))
        await s.stop()
    }

    @Test func clockMovedBackDoesNotFire() async throws {
        let now = Now(at(9, 30)), clock = ManualClock(), environment = FakeEnvironment()
        let s = source(TimeSchedule(unit: .minutes, every: 10), now: now, clock: clock, environment: environment)
        try await s.start(emit: { _ in })
        now.advance(-3600)
        environment.fire()
        await s.waitForPendingRefresh()
        #expect(await s.snapshot()[key] == .int(0))
        await s.stop()
    }

    @Test func stopCancelsTimer() async throws {
        let now = Now(at(8, 59)), clock = ManualClock()
        let s = source(TimeSchedule(unit: .daily, hour: 9), now: now, clock: clock)
        let log = Counter()
        try await s.start(emit: { _ in log.add() })
        await s.stop()
        now.advance(60)
        clock.advance(by: .seconds(60))
        await s.waitForPendingRefresh()
        #expect(log.count == 0)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}
