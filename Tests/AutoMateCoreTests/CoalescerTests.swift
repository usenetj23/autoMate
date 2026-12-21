import Foundation
import Testing
@testable import AutoMateCore

@Suite("Coalescer")
struct CoalescerTests {
    private func makeCoalescer(
        delay: Duration,
        maxWait: Duration? = nil,
        clock: ManualClock
    ) -> (Coalescer, AsyncStream<StateUpdate>.AsyncIterator) {
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        let coalescer = Coalescer(delay: delay, maxWait: maxWait, clock: clock) { continuation.yield($0) }
        return (coalescer, stream.makeAsyncIterator())
    }

    @Test("zerowy debounce przekazuje update natychmiast")
    func zeroDelayPassesThrough() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .zero, clock: clock)

        await coalescer.submit(.set("a", 1))

        #expect(await flushed.next()?.values == ["a": 1])
    }

    @Test("seria update'ów w oknie debounce daje jeden scalony flush")
    func burstIsMerged() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(500), clock: clock)

        await coalescer.submit(.set("a", 1))
        await coalescer.submit(StateUpdate(set: ["a": 2, "b": 3]))
        clock.advance(by: .milliseconds(500))

        #expect(await flushed.next()?.values == ["a": 2, "b": 3])
    }

    @Test("kolejny update restartuje okno; wcześniejszy timer nie robi przedwczesnego flusha")
    func newUpdateRestartsWindow() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(500), clock: clock)

        await coalescer.submit(.set("a", 1))
        clock.advance(by: .milliseconds(400))
        await coalescer.submit(.set("b", 2))            // restart okna: nowy termin = +500 ms
        clock.advance(by: .milliseconds(400))           // stary termin już minął, nowy jeszcze nie
        clock.advance(by: .milliseconds(100))           // nowy termin

        // Gdyby stary timer zadziałał, pierwszy flush zawierałby tylko "a".
        #expect(await flushed.next()?.values == ["a": 1, "b": 2])
    }

    @Test("po flushu kolejne update'y trafiają do nowej partii")
    func separateBatches() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(100), clock: clock)

        await coalescer.submit(.set("a", 1))
        clock.advance(by: .milliseconds(100))
        #expect(await flushed.next()?.values == ["a": 1])

        await coalescer.submit(.set("b", 2))
        clock.advance(by: .milliseconds(100))
        #expect(await flushed.next()?.values == ["b": 2])
    }

    @Test("cancel czeka na sink, który już trwa, więc po jego powrocie nic nie dopisze się do store")
    func cancelWaitsForInFlightSink() async {
        let clock = ManualClock()
        let log = EventLog()
        let (entered, enteredIn) = AsyncStream<Void>.makeStream()
        let (gate, gateIn) = AsyncStream<Void>.makeStream()
        let coalescer = Coalescer(delay: .milliseconds(100), clock: clock) { _ in
            enteredIn.yield()
            for await _ in gate { break }
            log.append("sink")
        }

        await coalescer.submit(.set("a", 1))
        clock.advance(by: .milliseconds(100))
        var wait = entered.makeAsyncIterator()
        await wait.next()                                 // sink trwa
        let cancelled = Task {
            await coalescer.cancel()
            log.append("cancel")
        }
        // Bez poprawki cancel() wraca od razu, więc "cancel" trafia do dziennika przed "sink".
        for _ in 0..<100 { await Task.yield() }
        gateIn.yield()
        await cancelled.value

        #expect(log.entries == ["sink", "cancel"])
    }

    @Test("partie trafiają do sinka w kolejności, nawet gdy poprzedni sink jeszcze trwa")
    func sinksNeverOverlapOrReorder() async {
        let clock = ManualClock()
        let log = EventLog()
        let (entered, enteredIn) = AsyncStream<Void>.makeStream()
        let (gate, gateIn) = AsyncStream<Void>.makeStream()
        let coalescer = Coalescer(delay: .milliseconds(100), clock: clock) { update in
            let name = update.values.keys.first?.raw ?? "?"
            if name == "first" {
                enteredIn.yield()
                for await _ in gate { break }              // pierwszy sink jest wolny
            }
            log.append(name)
        }

        await coalescer.submit(.set("first", 1))
        clock.advance(by: .milliseconds(100))
        var wait = entered.makeAsyncIterator()
        await wait.next()
        await coalescer.submit(.set("second", 2))
        clock.advance(by: .milliseconds(100))              // drugi flush, gdy pierwszy sink trwa
        // Drugi flush musi najpierw ustawić się w łańcuchu za pierwszym; inaczej cancel()
        // słusznie odrzuciłby jeszcze oczekującą partię.
        for _ in 0..<100 { await Task.yield() }
        gateIn.yield()
        await coalescer.cancel()                           // czeka na ostatni sink w łańcuchu

        #expect(log.entries == ["first", "second"])
    }

    @Test("cancel odrzuca oczekujące zmiany")
    func cancelDropsPending() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(100), clock: clock)

        await coalescer.submit(.set("dropped", 1))
        await coalescer.cancel()
        await coalescer.submit(.set("kept", 2))
        clock.advance(by: .milliseconds(100))

        #expect(await flushed.next()?.values == ["kept": 2])
    }

    @Test("maxWait wymusza flush, gdy źródło emituje częściej niż debounce i cisza nie nadchodzi")
    func maxWaitForcesFlush() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(100), maxWait: .milliseconds(250), clock: clock)

        await coalescer.submit(.set("a", 1))
        for step in 2...4 {
            clock.advance(by: .milliseconds(80))               // za krótko na debounce
            await coalescer.submit(.set("a", .int(step)))
        }
        clock.advance(by: .milliseconds(10))                   // 250 ms od pierwszego update'u

        #expect(await flushed.next()?.values == ["a": 4])
    }

    @Test("po wymuszonym flushu kolejna partia dostaje własny maxWait")
    func maxWaitRearmsPerBatch() async {
        let clock = ManualClock()
        var (coalescer, flushed) = makeCoalescer(delay: .milliseconds(100), maxWait: .milliseconds(250), clock: clock)

        await coalescer.submit(.set("a", 1))
        clock.advance(by: .milliseconds(250))
        #expect(await flushed.next()?.values == ["a": 1])

        await coalescer.submit(.set("b", 2))
        clock.advance(by: .milliseconds(90))
        await coalescer.submit(.set("b", 3))
        clock.advance(by: .milliseconds(90))
        await coalescer.submit(.set("b", 4))
        clock.advance(by: .milliseconds(70))                   // 250 ms od pierwszego update'u nowej partii
        #expect(await flushed.next()?.values == ["b": 4])
    }
}

@Suite(.timeLimit(.minutes(1))) struct CoalescerReuseTests {
    @Test func aCancelledCoalescerStillDeliversLaterUpdates() async {
        let clock = ManualClock()
        let received = Received()
        let coalescer = Coalescer(delay: .seconds(1), clock: clock) { await received.add($0) }
        await coalescer.submit(StateUpdate(set: ["a": .int(1)]))
        await coalescer.cancel()                                       // jak przy resync: stara partia znika
        await coalescer.submit(StateUpdate(set: ["a": .int(2)]))
        await clock.advance(by: .seconds(1))
        while await received.all.isEmpty { await Task.yield() }
        #expect(await received.all == [StateUpdate(set: ["a": .int(2)])])
    }
}

private actor Received {
    var all: [StateUpdate] = []
    func add(_ update: StateUpdate) { all.append(update) }
}
