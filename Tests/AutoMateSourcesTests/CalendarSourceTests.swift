import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("CalendarSource", .timeLimit(.minutes(1)))
struct CalendarSourceTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func event(_ title: String, from start: Double, to end: Double) -> CalendarEvent {
        CalendarEvent(
            id: "\(title)\(start)", title: title, start: at(start), end: at(end),
            calendar: "Praca", participation: .accepted)
    }

    private func makeSource(
        _ provider: FakeCalendarProvider, clock: ManualClock = ManualClock(),
        matchers: [CalendarMatcher] = []
    ) -> CalendarSource {
        let base = t0
        return CalendarSource(
            provider: provider, matchers: matchers, debounce: .zero, clock: clock,
            now: { base.addingTimeInterval(clock.now.offset.seconds) })
    }

    @Test("snapshot() odzwierciedla wydarzenia trwające teraz")
    func snapshotReflectsNow() async {
        let provider = FakeCalendarProvider([event("A", from: -5, to: 30)])
        let source = makeSource(provider, matchers: [CalendarMatcher(name: "a", titleContains: "A")])

        let state = await source.snapshot()

        #expect(state["calendar.busy"] == true)
        #expect(state["calendar.match.a.titles"] == .set(["A"]))
    }

    @Test("brak dostępu do kalendarza kończy start błędem denied(.calendars)")
    func deniedAccess() async {
        let provider = FakeCalendarProvider()
        provider.startError = .denied(.calendars)
        let source = makeSource(provider)

        await #expect(throws: SourceError.denied(.calendars)) {
            try await source.start(emit: { _ in })
        }
    }

    // MARK: - Niedokończony monit o zgodę

    private func awaitingStatus(_ source: CalendarSource, _ power: FakePowerProvider) async
        -> (registry: SourceRegistry, store: StateStore) {
        let store = StateStore()
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        await registry.register(PowerSource(provider: power, debounce: .zero))
        await registry.retain(["calendar.busy", "power.source"])
        return (registry, store)
    }

    private func waitForStatus(_ store: StateStore, _ expected: StateValue) async {
        let changes = await store.changes()
        var iterator = changes.makeAsyncIterator()
        while await store.get(.sourceStatus("calendar")) != expected {
            guard await iterator.next() != nil else { return }
        }
    }

    @Test("niedokończony monit nie wstrzymuje rejestru; po zgodzie źródło samo startuje")
    func pendingPromptDoesNotBlockOtherSources() async {
        let provider = FakeCalendarProvider([event("A", from: -5, to: 30)])
        provider.access = .undetermined
        let (gate, open) = AsyncStream<Void>.makeStream()
        provider.holdRequest(until: gate)

        // Wisząca zgoda w łańcuchu rejestru zawiesiłaby już samo `retain`. Anulowanie (limit czasu testu)
        // otwiera bramkę, więc regresja kończy się porażką, a nie zawieszeniem.
        let (registry, store) = await withTaskCancellationHandler {
            await awaitingStatus(makeSource(provider), FakePowerProvider())
        } onCancel: {
            open.finish()
        }

        #expect(await store.get(.sourceStatus("calendar")) == "unavailable:oczekiwanie na zgodę")
        #expect(await store.get(.sourceStatus("power")) == "active")
        await provider.waitForRequest()

        await registry.retryFailed()                      // aktywacja aplikacji w trakcie monitu
        #expect(provider.requestCount == 1)               // drugiego monitu nie ma

        provider.access = .granted
        open.finish()
        await waitForStatus(store, "active")
        #expect(await store.get("calendar.busy") == true)
        await registry.shutdown()
    }

    @Test("odmowa w monicie daje status denied")
    func pendingPromptDenied() async {
        let provider = FakeCalendarProvider()
        provider.access = .undetermined
        let (gate, open) = AsyncStream<Void>.makeStream()
        provider.holdRequest(until: gate)
        let (registry, store) = await withTaskCancellationHandler {
            await awaitingStatus(makeSource(provider), FakePowerProvider())
        } onCancel: {
            open.finish()
        }

        provider.startError = .denied(.calendars)
        open.finish()

        await waitForStatus(store, "denied:calendars")
        await registry.shutdown()
    }

    @Test("błąd prośby o zgodę trafia do statusu i nie powoduje pętli monitów")
    func failedRequestIsReportedOnce() async {
        struct Failure: LocalizedError { var errorDescription: String? { "awaria TCC" } }
        let provider = FakeCalendarProvider()
        provider.access = .undetermined
        provider.failRequest(with: Failure())
        let (registry, store) = await awaitingStatus(makeSource(provider), FakePowerProvider())

        await waitForStatus(store, "unavailable:nie udało się poprosić o zgodę: awaria TCC")
        #expect(provider.requestCount == 1)
        await registry.shutdown()
    }

    @Test("timer budzi się dokładnie na starcie wydarzenia i emituje zmianę")
    func timerFiresAtBoundary() async throws {
        let clock = ManualClock()
        let provider = FakeCalendarProvider([event("A", from: 10, to: 40)])
        let source = makeSource(provider, clock: clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        clock.advance(by: .seconds(9 * 60))
        clock.advance(by: .seconds(60))

        let update = await updates.next()
        #expect(update?.values["calendar.busy"] == true)
    }

    @Test("po końcu wydarzenia klucze opcjonalne są usuwane")
    func endRemovesOptionalKeys() async throws {
        let clock = ManualClock()
        let provider = FakeCalendarProvider([event("A", from: -5, to: 10)])
        let m = CalendarMatcher(name: "a", titleContains: "A")
        let source = makeSource(provider, clock: clock, matchers: [m])
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        clock.advance(by: .seconds(10 * 60))

        let update = await updates.next()
        #expect(update?.values["calendar.busy"] == false)
        #expect(update?.removed.contains("calendar.match.a.end") == true)
    }

    @Test("lead: upcoming zapala się przed startem")
    func leadBoundary() async throws {
        let clock = ManualClock()
        let provider = FakeCalendarProvider([event("A", from: 30, to: 60)])
        let m = CalendarMatcher(name: "a", titleContains: "A", lead: .seconds(5 * 60))
        let source = makeSource(provider, clock: clock, matchers: [m])
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        clock.advance(by: .seconds(25 * 60))

        let update = await updates.next()
        #expect(update?.values["calendar.match.a.upcoming"] == true)
        #expect(update?.values["calendar.busy"] == false)
    }

    @Test("zmiana w magazynie (callback dostawcy) wymusza przeliczenie")
    func providerChangeRecomputes() async throws {
        let provider = FakeCalendarProvider()
        let source = makeSource(provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setEvents([event("Nowe", from: -1, to: 20)])
        provider.trigger()

        #expect(await updates.next()?.values["calendar.busy"] == true)
    }

    @Test("po stop() timer nie emituje, a dostawca jest zatrzymany")
    func stopCancelsTimer() async throws {
        let clock = ManualClock()
        let provider = FakeCalendarProvider([event("A", from: 10, to: 40)])
        let source = makeSource(provider, clock: clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        await source.stop()
        await source.stop()                               // idempotentne
        clock.advance(by: .seconds(10 * 60))
        for _ in 0..<50 { await Task.yield() }
        continuation.finish()

        #expect(await updates.next() == nil)
        #expect(provider.stopCount >= 1)
    }

    @Test("równoległe odświeżenia nie zostawiają w store nieaktualnego stanu")
    func concurrentRefreshesKeepNewestState() async throws {
        let provider = FakeCalendarProvider()
        let source = makeSource(provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        let (entered, enteredIn) = AsyncStream<Void>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        provider.onFetch { number in
            guard number == 1 else { return }
            enteredIn.yield()
            gate.wait()                                   // odświeżenie A utknęło ze starymi danymi
        }
        DispatchQueue.global().async { provider.trigger() }
        var wait = entered.makeAsyncIterator()
        await wait.next()

        provider.setEvents([event("Nowe", from: -1, to: 20)])
        DispatchQueue.global().async { provider.trigger() }      // odświeżenie B z nowymi danymi
        // Bez serializacji B zdąży pobrać i wyemitować przed A; z nią czeka na A.
        for _ in 0..<300 where provider.fetchCount < 2 { try await Task.sleep(for: .milliseconds(1)) }
        gate.signal()

        var last: StateUpdate?
        for _ in 0..<2 { last = await updates.next() }
        #expect(last?.values["calendar.busy"] == true)
    }

    @Test("okno pobierania uwzględnia lead, więc upcoming zapala się o czasie także tuż za horyzontem")
    func leadBeyondHorizon() async throws {
        let clock = ManualClock()
        // horyzont 24 h, lead 1 h, start za 24 h 30 min => upcoming od 23 h 30 min
        let provider = FakeCalendarProvider([event("A", from: 24 * 60 + 30, to: 24 * 60 + 60)])
        let m = CalendarMatcher(name: "a", titleContains: "A", lead: .seconds(3600))
        let source = makeSource(provider, clock: clock, matchers: [m])
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        clock.advance(by: .seconds(23 * 3600 + 30 * 60))

        #expect(await updates.next()?.values["calendar.match.a.upcoming"] == true)
    }

    @Test("deklaracja źródła")
    func declaration() {
        let source = makeSource(FakeCalendarProvider())
        #expect(source.provides == ["calendar.*"])
        #expect(source.requires == [.calendars])
    }

    @Test("endOffset > 0: wydarzenie zakończone 5 min temu nadal jest w events")
    func recentlyEndedEventStaysWithEndOffset() async {
        let provider = FakeCalendarProvider([event("A", from: -65, to: -5)])
        let m = CalendarMatcher(name: "a", endOffset: .seconds(600), publishesEvents: true)
        let source = makeSource(provider, matchers: [m])

        let state = await source.snapshot()

        #expect(state[StateKey("calendar.match.a.events")] == .set(["A-65.0@\(Int(at(-65).timeIntervalSince1970))\tA"]))
    }

    @Test("ujemny startOffset: zasięg pobierania sięga za horyzont o |startOffset|")
    func negativeStartOffsetExtendsReach() async {
        let provider = FakeCalendarProvider()
        let m = CalendarMatcher(name: "a", startOffset: .seconds(-600), publishesEvents: true)
        let source = makeSource(provider, matchers: [m])

        _ = await source.snapshot()

        #expect(provider.lastRange?.to == t0.addingTimeInterval(24 * 3600 + 600))
    }

    @Test("przesunięcia bez publishesEvents nie dodają punktów granicznych")
    func offsetsWithoutPublishingAddNoBoundary() {
        let e = event("A", from: 100, to: 200)
        let m = CalendarMatcher(name: "a", startOffset: .seconds(-300), endOffset: .seconds(600))
        let next = CalendarEvaluator.nextBoundary(events: [e], matchers: [m], filter: .default, now: at(0))
        #expect(next == at(100))
        let after = CalendarEvaluator.nextBoundary(events: [e], matchers: [m], filter: .default, now: at(100))
        #expect(after == at(200))
    }
}
