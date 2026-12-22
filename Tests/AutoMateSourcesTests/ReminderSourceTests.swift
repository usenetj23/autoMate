import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)          // 2027-01-15 08:00:00 UTC
private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}
private func item(_ id: String, due: ReminderDue? = nil, completed: Date? = nil, created: Date? = nil, list: String = "dom") -> ReminderItem {
    ReminderItem(id: id, title: "T-\(id)", listID: list, listName: "Lista \(list)", due: due, completedAt: completed, createdAt: created)
}
private let any = ReminderMatch(name: "a")
private let dueKey: StateKey = "reminders.a.due"
private let completedKey: StateKey = "reminders.a.completed"

private func ids(_ value: StateValue?) -> Set<String>? {
    guard case .set(let elements)? = value else { return nil }
    return Set(elements.compactMap { ReminderElement.decode($0)?.title })
}

@Suite struct ReminderMemoryTests {
    private func memory(_ matches: [ReminderMatch] = [any]) -> ReminderMemory { ReminderMemory(matches: matches, calendar: utc) }

    @Test func nothingIsPublishedBeforeTheFirstSuccessfulFetch() {
        #expect(memory().state.isEmpty)
        #expect(ids(memory().merging(ReminderBatch(), now: t0).state[dueKey]) == [])
    }

    @Test func dueContainsOnlyRemindersWhoseMomentHasPassed() {
        let batch = ReminderBatch(open: [
            item("past", due: .moment(at(-5))), item("now", due: .moment(t0)), item("future", due: .moment(at(5))),
            item("ancient", due: .moment(at(-60 * 24 * 8))), item("undated"),
        ])
        let merged = memory().merging(batch, now: t0)
        #expect(ids(merged.state[dueKey]) == ["T-past", "T-now"])
        #expect(merged.nextDue(after: t0) == at(5))
    }

    @Test func dateOnlyRemindersFireAtTheChosenHour() {
        let today = ReminderDue.local(DateComponents(year: 2027, month: 1, day: 15))
        let late = ReminderMatch(name: "a", dayMinutes: 9 * 60)
        let merged = memory([late]).merging(ReminderBatch(open: [item("d", due: today)]), now: t0)
        #expect(ids(merged.state[dueKey]) == [])
        #expect(merged.nextDue(after: t0) == at(60))
        #expect(ids(merged.merging(ReminderBatch(open: [item("d", due: today)]), now: at(60)).state[dueKey]) == ["T-d"])
    }

    @Test func travellingToAnotherZoneDoesNotAnnounceAFloatingReminderAgain() {
        let floating = ReminderDue.local(DateComponents(year: 2027, month: 1, day: 15, hour: 7, minute: 30))
        #expect(floating.date(dayMinutes: 0, calendar: utc) == at(-30))
        var tokyo = utc
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(floating.date(dayMinutes: 0, calendar: tokyo) != at(-30))
        #expect(floating.stamp == "2027-1-15T7:30")
    }

    @Test func aReminderCreatedAfterItsMomentNeverBecomesDue() {
        let merged = memory().merging(ReminderBatch(open: [item("x", due: .moment(at(-5)), created: at(-1))]), now: t0)
        #expect(ids(merged.state[dueKey]) == [])
    }

    @Test func listsFilterBothSetsAndAnEmptyFilterMeansEveryList() {
        let batch = ReminderBatch(
            open: [item("1", due: .moment(t0), list: "dom"), item("2", due: .moment(t0), list: "praca")],
            completed: [item("3", completed: t0, list: "dom"), item("4", completed: t0, list: "praca")])
        let state = memory([any, ReminderMatch(name: "b", lists: ["praca"])]).merging(batch, now: t0).state
        #expect(ids(state[dueKey]) == ["T-1", "T-2"] && ids(state[completedKey]) == ["T-3", "T-4"])
        #expect(ids(state["reminders.b.due"]) == ["T-2"] && ids(state["reminders.b.completed"]) == ["T-4"])
    }

    @Test func aListThatVanishesForAMomentDoesNotAnnounceItsRemindersAgain() {
        let batch = ReminderBatch(open: [item("1", due: .moment(t0))], completed: [item("2", completed: t0)])
        let first = memory().merging(batch, now: t0)
        #expect(first.merging(ReminderBatch(), now: at(1)).state == first.state)
        let aged = first.merging(ReminderBatch(), now: at(60 * 24 * 8))
        #expect(ids(aged.state[dueKey]) == [] && ids(aged.state[completedKey]) == [])
    }

    @Test func aRenamedReminderKeepsItsElement() {
        let first = memory().merging(ReminderBatch(open: [item("1", due: .moment(t0))]), now: t0)
        var renamed = item("1", due: .moment(t0))
        renamed.title = "Inny"
        #expect(first.merging(ReminderBatch(open: [renamed]), now: at(1)).state == first.state)
    }

    @Test func rescheduledAndRepeatingRemindersAreNewElements() {
        let first = memory().merging(ReminderBatch(open: [item("1", due: .moment(t0))]), now: t0)
        let later = first.merging(ReminderBatch(open: [item("1", due: .moment(at(10)))]), now: at(10))
        guard case .set(let before)? = first.state[dueKey], case .set(let after)? = later.state[dueKey] else {
            Issue.record("brak zbioru"); return
        }
        #expect(after.subtracting(before).count == 1)
    }

    @Test func completionWithoutADateIsAnnouncedOnceEvenWhenTheDateArrivesLater() {
        let open = memory().merging(ReminderBatch(open: [item("1")]), now: t0)
        #expect(open.openIDs == ["1"])
        let done = open.merging(ReminderBatch(completed: [item("1")]), now: at(1))
        #expect(ids(done.state[completedKey]) == ["T-1"])
        #expect(done.merging(ReminderBatch(completed: [item("1", completed: at(1))]), now: at(2)).state == done.state)
        // ponownie otwarte i ukończone: nowe ukończenie
        let reopened = done.merging(ReminderBatch(open: [item("1")]), now: at(3))
        #expect(ids(reopened.state[completedKey]) == [])
    }

    @Test func elementsSurviveTabsInNames() {
        let encoded = ReminderElement(key: "id@1", list: "a\tb", title: "x\ty").encoded
        #expect(ReminderElement.decode(encoded) == ReminderElement(key: "id@1", list: "a b", title: "x\ty"))
        #expect(ReminderElement.decode("bez tabulatora") == nil)
    }
}

@Suite("ReminderSource", .timeLimit(.minutes(1)))
struct ReminderSourceTests {
    private func makeSource(_ provider: FakeReminderProvider, clock: ManualClock = ManualClock()) -> ReminderSource {
        ReminderSource(
            provider: provider, matches: [any], debounce: .zero, clock: clock, calendar: utc,
            now: { t0.addingTimeInterval(clock.now.offset.seconds) })
    }

    private func started(_ source: ReminderSource) async throws
        -> (updates: AsyncStream<StateUpdate>.Iterator, finish: @Sendable () -> Void) {
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start(emit: { continuation.yield($0) })
        _ = await source.snapshot()                       // rejestr zawsze czyta migawkę po starcie
        var updates = stream.makeAsyncIterator()
        _ = await updates.next()
        return (updates, { continuation.finish() })
    }

    @Test func deniedAccessFailsTheStart() async {
        let provider = FakeReminderProvider()
        provider.access = .denied
        await #expect(throws: SourceError.denied(.reminders)) { try await makeSource(provider).start(emit: { _ in }) }
    }

    @Test func pendingPromptDoesNotBlockTheStartAndRetriesAfterTheAnswer() async {
        let provider = FakeReminderProvider()
        provider.access = .undetermined
        let source = makeSource(provider)
        let (retried, retry) = AsyncStream<Void>.makeStream()
        source.setRetryHandler { retry.yield() }
        await #expect(throws: SourceError.unavailable(CalendarSource.awaitingAccessReason)) { try await source.start(emit: { _ in }) }
        var iterator = retried.makeAsyncIterator()
        _ = await iterator.next()
        #expect(provider.requestCount == 1)
        await #expect(throws: Never.self) { try await source.start(emit: { _ in }) }
    }

    @Test func theTimerFiresAtTheDueMoment() async throws {
        let clock = ManualClock()
        let provider = FakeReminderProvider(open: [item("1", due: .moment(at(10)))])
        let source = makeSource(provider, clock: clock)
        var (updates, _) = try await started(source)
        clock.advance(by: .seconds(600))
        #expect(ids(await updates.next()?.values[dueKey]) == ["T-1"])
        await source.stop()                               // trzyma źródło przy życiu do końca testu
    }

    @Test func aSyncedCompletionIsPublished() async throws {
        let provider = FakeReminderProvider(open: [item("1")])
        let source = makeSource(provider)
        var (updates, _) = try await started(source)
        provider.set(completed: [item("1", completed: t0)])
        provider.trigger()
        #expect(ids(await updates.next()?.values[completedKey]) == ["T-1"])
        #expect(provider.lastKnownOpen == ["1"])
        await source.stop()
    }

    @Test func aFailedFetchKeepsThePreviousStateAndIsRetried() async throws {
        let clock = ManualClock()
        let provider = FakeReminderProvider(completed: [item("1", completed: t0)])
        let source = makeSource(provider, clock: clock)
        var (updates, _) = try await started(source)
        provider.failFetches()
        #expect(ids(await source.snapshot()[completedKey]) == ["T-1"])
        _ = await updates.next()
        provider.set(completed: [item("1", completed: t0), item("2", completed: t0)])
        clock.advance(by: ReminderSource.retryDelay)
        #expect(ids(await updates.next()?.values[completedKey]) == ["T-1", "T-2"])
    }

    @Test func aSlowFetchWithOldDataDoesNotUndoANewerOne() async throws {
        let provider = FakeReminderProvider(open: [item("1")])
        let source = makeSource(provider)
        _ = try await started(source)
        let (gate, open) = AsyncStream<Void>.makeStream()
        provider.hold(fetch: 2, until: gate)
        let slow = Task { await source.snapshot() }
        await provider.waitForFetch(2)
        provider.set(open: [item("2", due: .moment(at(-1)))], completed: [])
        #expect(ids(await source.snapshot()[dueKey]) == ["T-2"])
        open.finish()
        #expect(ids(await slow.value[dueKey]) == ["T-2"])
        _ = await source.snapshot()
        #expect(provider.lastKnownOpen == ["2"])
    }

    @Test func stopIsIdempotentAndSilencesTheTimer() async throws {
        let clock = ManualClock()
        let provider = FakeReminderProvider(open: [item("1", due: .moment(at(10)))])
        let source = makeSource(provider, clock: clock)
        var (updates, finish) = try await started(source)
        await source.stop()
        await source.stop()
        clock.advance(by: .seconds(600))
        for _ in 0..<50 { await Task.yield() }
        finish()
        #expect(await updates.next() == nil)
        #expect(provider.stopCount == 2)
    }
}
