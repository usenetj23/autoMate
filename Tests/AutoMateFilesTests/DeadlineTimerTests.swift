import Foundation
import Testing
import AutoMateSources
@testable import AutoMateFiles

private final class WallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var date: Date { lock.withLock { value } }
    func set(_ new: Date) { lock.withLock { value = new } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private final class FakeEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private(set) var startCount = 0, stopCount = 0
    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { handler = onChange; startCount += 1 } }
    func stop() { lock.withLock { handler = nil; stopCount += 1 } }
    func fire() { lock.withLock { handler }?() }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite(.timeLimit(.minutes(1))) struct DeadlineTimerTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Rig {
        let timer: DeadlineTimer
        let clock: ManualClock
        let wall: WallClock
        let environment: FakeEnvironment
        let due: AsyncStream<Void>
        let count: Counter
    }

    private func rig() -> Rig {
        let clock = ManualClock(), wall = WallClock(start), environment = FakeEnvironment(), count = Counter()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let timer = DeadlineTimer(clock: clock, now: { wall.date }, environment: environment, onDue: { count.add(); continuation.yield() })
        return Rig(timer: timer, clock: clock, wall: wall, environment: environment, due: stream, count: count)
    }

    private func settle() async { for _ in 0..<30 { await Task.yield() } }

    @Test func firesOnceExactlyWhenTheDeadlinePassesAndForgetsIt() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(10))
        r.wall.advance(9); r.clock.advance(by: .seconds(9))
        await settle()
        #expect(r.count.value == 0)
        r.wall.advance(1); r.clock.advance(by: .seconds(1))
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        #expect(r.timer.currentDeadline == nil)
        r.wall.advance(100); r.clock.advance(by: .seconds(100))
        await settle()
        #expect(r.count.value == 1)                                          // jeden termin = jedno odpalenie
        r.timer.stop()
    }

    @Test func aDeadlineInThePastFiresAsapButNeverSynchronously() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(-5))
        #expect(r.count.value == 0)                                          // setDeadline nie woła onDue wprost (reentrancja w silniku)
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        r.timer.stop()
    }

    @Test func replacingOrClearingTheDeadlineCancelsTheOldOne() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(10))
        r.timer.setDeadline(start.addingTimeInterval(50))
        r.wall.advance(10); r.clock.advance(by: .seconds(10))
        await settle()
        #expect(r.count.value == 0)                                          // stary termin nie odpala
        r.timer.setDeadline(nil)
        r.wall.advance(100); r.clock.advance(by: .seconds(100))
        await settle()
        #expect(r.count.value == 0)
        #expect(r.timer.currentDeadline == nil)
        r.timer.stop()
    }

    @Test func settingTheSameDeadlineAgainKeepsTheRunningTimer() async {
        let r = rig()
        r.timer.start()
        let deadline = start.addingTimeInterval(20)
        r.timer.setDeadline(deadline)
        r.timer.setDeadline(deadline)
        r.wall.advance(20); r.clock.advance(by: .seconds(20))
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        await settle()
        #expect(r.count.value == 1)
        r.timer.stop()
    }

    @Test func aDistantDeadlineIsApproachedInHorizonSteps() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(3 * 86_400))
        for _ in 0..<2 {
            r.wall.advance(DeadlineTimer.horizon); r.clock.advance(by: .seconds(DeadlineTimer.horizon))
            await settle()
            #expect(r.count.value == 0)                                      // wybudzenie na horyzoncie tylko uzbraja ponownie
        }
        r.wall.advance(DeadlineTimer.horizon); r.clock.advance(by: .seconds(DeadlineTimer.horizon))
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        r.timer.stop()
    }

    @Test func aWakeBeforeTheWallClockReachesTheDeadlineJustRearms() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(10))
        r.clock.advance(by: .seconds(10))                                    // zegar ciągły poszedł, ścienny stoi (np. cofnięty)
        await settle()
        #expect(r.count.value == 0)
        r.wall.advance(10)
        r.environment.fire()                                                 // sygnał o zmianie zegara: sprawdza od nowa
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        r.timer.stop()
    }

    @Test func aWallClockJumpForwardFiresWithoutWaitingForTheContinuousClock() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(3600))
        r.wall.advance(7200)                                                 // ktoś przestawił zegar o 2 h
        r.environment.fire()
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        r.timer.stop()
    }

    @Test func stopPausesAndStartResumesWithTheRememberedDeadline() async {
        let r = rig()
        r.timer.start()
        r.timer.setDeadline(start.addingTimeInterval(10))
        r.timer.stop()
        #expect(r.environment.stopCount == 1 && r.timer.currentDeadline != nil)
        r.wall.advance(10); r.clock.advance(by: .seconds(10))
        await settle()
        #expect(r.count.value == 0)                                          // zatrzymany nie odpala
        r.timer.start()                                                      // termin już minął: odpala od razu po starcie
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1 && r.environment.startCount == 2)
        r.timer.stop()
    }

    @Test func aDeadlineSetBeforeStartWaitsForStart() async {
        let r = rig()
        r.timer.setDeadline(start.addingTimeInterval(-1))
        await settle()
        #expect(r.count.value == 0)
        r.timer.start()
        var iterator = r.due.makeAsyncIterator()
        await iterator.next()
        #expect(r.count.value == 1)
        r.timer.stop()
    }
}
