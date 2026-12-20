import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("CalendarEvaluator")
struct CalendarEvaluatorTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func event(
        _ title: String = "Spotkanie",
        from start: Double = 0, to end: Double = 60,
        location: String? = nil,
        calendar: String = "Praca",
        allDay: Bool = false,
        availability: CalendarEvent.Availability = .busy,
        participation: CalendarEvent.Participation = .accepted,
        cancelled: Bool = false
    ) -> CalendarEvent {
        CalendarEvent(
            id: "\(title)-\(start)", title: title, location: location,
            start: at(start), end: at(end), isAllDay: allDay, calendar: calendar,
            availability: availability, participation: participation, isCancelled: cancelled)
    }

    private func state(
        _ events: [CalendarEvent], _ matchers: [CalendarMatcher] = [],
        filter: CalendarFilter = .default, now: Double = 30
    ) -> [StateKey: StateValue] {
        CalendarEvaluator.state(events: events, matchers: matchers, filter: filter, now: at(now))
    }

    // MARK: - Filtry domyślne

    @Test("calendar.busy: trwające wydarzenie włącza, brak wyłącza")
    func busyReflectsOngoingEvent() {
        #expect(state([event()])["calendar.busy"] == true)
        #expect(state([event()], now: 90)["calendar.busy"] == false)
        #expect(state([event()], now: 60)["calendar.busy"] == false)   // koniec jest wyłączny
        #expect(state([event()], now: 0)["calendar.busy"] == true)     // początek włączny
    }

    @Test("domyślny filtr odrzuca całodniowe, odrzucone, anulowane i 'wolny'")
    func defaultFilterDropsNoise() {
        let noise = [
            event("a", allDay: true),
            event("b", participation: .declined),
            event("c", cancelled: true),
            event("d", availability: .free),
        ]
        #expect(state(noise)["calendar.busy"] == false)
    }

    @Test("filtr można poluzować: całodniowe liczą się, gdy excludeAllDay = false")
    func relaxedFilter() {
        var filter = CalendarFilter.default
        filter.excludeAllDay = false
        #expect(state([event(allDay: true)], filter: filter)["calendar.busy"] == true)
    }

    @Test("lista kalendarzy ogranicza wydarzenia do wskazanych")
    func calendarWhitelist() {
        var filter = CalendarFilter.default
        filter.calendars = ["Praca"]
        #expect(state([event(calendar: "Prywatny")], filter: filter)["calendar.busy"] == false)
        #expect(state([event(calendar: "Praca")], filter: filter)["calendar.busy"] == true)
    }

    // MARK: - Dopasowania

    @Test("dopasowanie po tytule ignoruje wielkość liter i wskazuje klucze nazwane")
    func titleMatcher() {
        let m = CalendarMatcher(name: "standup", titleContains: "STANDUP")
        let s = state([event("Daily standup", location: "Teams")], [m])

        #expect(s["calendar.match.standup.active"] == true)
        #expect(s["calendar.match.standup.titles"] == .set(["Daily standup"]))
        #expect(s["calendar.match.standup.location"] == "Teams")
        #expect(s["calendar.match.standup.end"] == .date(at(60)))
    }

    @Test("kryteria dopasowania łączą się przez AND")
    func criteriaAreAnded() {
        let m = CalendarMatcher(name: "m", titleContains: "standup", locationContains: "teams")
        #expect(state([event("standup", location: "Sala 3")], [m])["calendar.match.m.active"] == false)
        #expect(state([event("standup", location: "MS Teams")], [m])["calendar.match.m.active"] == true)
    }

    @Test("czas trwania: min i max")
    func durationCriteria() {
        let long = CalendarMatcher(name: "long", minDuration: .seconds(45 * 60))
        let short = CalendarMatcher(name: "short", maxDuration: .seconds(15 * 60))
        let events = [event("x", from: 0, to: 60)]
        let s = state(events, [long, short])
        #expect(s["calendar.match.long.active"] == true)
        #expect(s["calendar.match.short.active"] == false)
    }

    @Test("wyrażenie regularne w tytule")
    func titleRegex() {
        let m = CalendarMatcher(name: "r", titleRegex: "^(1:1|sync)\\b")
        #expect(state([event("sync zespołu")], [m])["calendar.match.r.active"] == true)
        #expect(state([event("resync")], [m])["calendar.match.r.active"] == false)
    }

    @Test("dopasowanie po kalendarzu")
    func calendarCriterion() {
        let m = CalendarMatcher(name: "k", calendars: ["Klient"])
        #expect(state([event(calendar: "Praca")], [m])["calendar.match.k.active"] == false)
        #expect(state([event(calendar: "Klient")], [m])["calendar.match.k.active"] == true)
    }

    @Test("bez trwającego dopasowania klucze opcjonalne nie istnieją, a active = false")
    func inactiveOmitsOptionalKeys() {
        let m = CalendarMatcher(name: "m", titleContains: "x")
        let s = state([event("y")], [m])

        #expect(s["calendar.match.m.active"] == false)
        #expect(s["calendar.match.m.titles"] == .set([]))
        #expect(s["calendar.match.m.location"] == nil)
        #expect(s["calendar.match.m.end"] == nil)
        #expect(CalendarEvaluator.allKeys(matchers: [m]).contains("calendar.match.m.end"))
    }

    @Test("przy nakładających się wydarzeniach end to najpóźniejszy koniec, titles wszystkie")
    func overlappingEvents() {
        let m = CalendarMatcher(name: "m", titleContains: "x")
        let s = state([event("x1", from: 0, to: 40), event("x2", from: 10, to: 90)], [m])
        #expect(s["calendar.match.m.titles"] == .set(["x1", "x2"]))
        #expect(s["calendar.match.m.end"] == .date(at(90)))
    }

    // MARK: - Lead time

    @Test("upcoming: true w oknie [start - lead, start), a nie po starcie")
    func upcomingWindow() {
        let m = CalendarMatcher(name: "m", titleContains: "x", lead: .seconds(5 * 60))
        let e = [event("x", from: 60, to: 120)]
        #expect(state(e, [m], now: 54)["calendar.match.m.upcoming"] == false)
        #expect(state(e, [m], now: 55)["calendar.match.m.upcoming"] == true)
        #expect(state(e, [m], now: 59)["calendar.match.m.upcoming"] == true)
        #expect(state(e, [m], now: 60)["calendar.match.m.upcoming"] == false)
        #expect(state(e, [m], now: 60)["calendar.match.m.active"] == true)
    }

    @Test("dopasowanie bez lead nie publikuje upcoming")
    func noLeadNoUpcoming() {
        let m = CalendarMatcher(name: "m", titleContains: "x")
        #expect(state([event("x", from: 60, to: 90)], [m], now: 59)["calendar.match.m.upcoming"] == nil)
        #expect(!CalendarEvaluator.allKeys(matchers: [m]).contains("calendar.match.m.upcoming"))
    }

    // MARK: - Najbliższa granica

    @Test("nextBoundary: najbliższy start, koniec lub start - lead po 'teraz'")
    func nextBoundary() {
        let m = CalendarMatcher(name: "m", titleContains: "x", lead: .seconds(10 * 60))
        let e = [event("x", from: 60, to: 120)]

        func next(_ now: Double) -> Date? {
            CalendarEvaluator.nextBoundary(events: e, matchers: [m], filter: .default, now: at(now))
        }
        #expect(next(0) == at(50))      // start - lead
        #expect(next(50) == at(60))     // start
        #expect(next(60) == at(120))    // koniec
        #expect(next(120) == nil)
    }

    @Test("nextBoundary uwzględnia calendar.busy bez żadnych dopasowań")
    func nextBoundaryWithoutMatchers() {
        let next = CalendarEvaluator.nextBoundary(
            events: [event(from: 10, to: 20)], matchers: [], filter: .default, now: at(0))
        #expect(next == at(10))
    }

    @Test("nextBoundary pomija wydarzenia odfiltrowane")
    func nextBoundaryIgnoresFiltered() {
        let next = CalendarEvaluator.nextBoundary(
            events: [event(from: 10, to: 20, allDay: true)], matchers: [], filter: .default, now: at(0))
        #expect(next == nil)
    }

    // MARK: - Wydarzenia „wolny” (np. iCloud na macOS nie pozwala ustawić zajętości)

    @Test("includeFree: dopasowanie widzi wydarzenia 'wolny', a calendar.busy nadal nie")
    func includeFreePerMatcher() {
        let free = event("Praca", availability: .free)
        let strict = CalendarMatcher(name: "strict", titleContains: "Praca")
        let lenient = CalendarMatcher(name: "lenient", titleContains: "Praca", includeFree: true)

        let s = state([free], [strict, lenient])

        #expect(s["calendar.match.strict.active"] == false)
        #expect(s["calendar.match.lenient.active"] == true)
        #expect(s["calendar.busy"] == false)
    }

    @Test("includeFree nie obchodzi pozostałych filtrów (całodniowe nadal odpadają)")
    func includeFreeKeepsOtherFilters() {
        let m = CalendarMatcher(name: "m", includeFree: true)
        let s = state([event(allDay: true, availability: .free)], [m])
        #expect(s["calendar.match.m.active"] == false)
    }

    @Test("nextBoundary uwzględnia granice wydarzeń 'wolny' widzianych przez dopasowanie")
    func nextBoundaryIncludesFreeForLenientMatcher() {
        let free = [event("Praca", from: 10, to: 20, availability: .free)]
        let lenient = CalendarMatcher(name: "l", includeFree: true)
        let strict = CalendarMatcher(name: "s")

        func next(_ m: CalendarMatcher) -> Date? {
            CalendarEvaluator.nextBoundary(events: free, matchers: [m], filter: .default, now: at(0))
        }
        #expect(next(lenient) == at(10))
        #expect(next(strict) == nil)
    }

    @Test("kalendarze można wskazać także identyfikatorem (nazwy mogą się powtarzać między kontami)")
    func calendarByIdentifier() {
        let a = CalendarEvent(id: "1", title: "x", start: at(0), end: at(60), calendar: "Praca",
                              calendarID: "icloud-1")
        let b = CalendarEvent(id: "2", title: "x", start: at(0), end: at(60), calendar: "Praca",
                              calendarID: "google-9")
        var filter = CalendarFilter.default
        filter.calendars = ["google-9"]
        let s = state([a], filter: filter)
        #expect(s["calendar.busy"] == false)
        #expect(state([b], filter: filter)["calendar.busy"] == true)
    }

    // MARK: - Przesunięcia, własny filtr, zdarzenia per wydarzenie

    private func timed(_ id: String, _ title: String, _ start: Double, _ end: Double,
                       availability: CalendarEvent.Availability = .busy) -> CalendarEvent {
        CalendarEvent(id: id, title: title, start: at(start), end: at(end), calendar: "Praca",
                      availability: availability, participation: .accepted)
    }

    private var abEvents: [CalendarEvent] { [timed("1", "A", 780, 840), timed("2", "B", 840, 900)] }

    private func events(_ m: CalendarMatcher, now: Double, list: [CalendarEvent]? = nil) -> StateValue? {
        state(list ?? abEvents, [m], now: now)[StateKey("calendar.match.\(m.name).events")]
    }

    /// Element zbioru `events`: identyfikator wystąpienia i tytuł.
    private func element(_ id: String, _ title: String, _ start: Double) -> String {
        "\(id)@\(Int(at(start).timeIntervalSince1970))\t\(title)"
    }

    @Test("stykające się wystąpienia serii (to samo id) są osobnymi elementami")
    func recurringOccurrencesAreDistinct() {
        let series = [timed("seria", "A", 780, 840), timed("seria", "A", 840, 900)]
        let m = CalendarMatcher(name: "x", publishesEvents: true)
        #expect(events(m, now: 810, list: series) == .set([element("seria", "A", 780)]))
        #expect(events(m, now: 850, list: series) == .set([element("seria", "A", 840)]))
    }

    @Test("okno odpalenia: start + przesunięcie … koniec + przesunięcie; puste, gdy start nie wypada przed końcem")
    func fireWindowEmptyWhenOffsetsCross() throws {
        let event = timed("1", "A", 780, 810)
        let shifted = CalendarMatcher(name: "x", startOffset: .seconds(-300), endOffset: .seconds(600), publishesEvents: true)
        let window = try #require(CalendarEvaluator.fireWindow(of: event, matcher: shifted))
        #expect(window.start == at(775))
        #expect(window.end == at(820))

        let crossed = CalendarMatcher(name: "y", startOffset: .seconds(1800), publishesEvents: true)  // dokładnie koniec
        #expect(CalendarEvaluator.fireWindow(of: event, matcher: crossed) == nil)
        #expect(events(crossed, now: 810, list: [event]) == .set([]))
        let beyond = CalendarMatcher(name: "z", startOffset: .seconds(7200), publishesEvents: true)
        #expect(CalendarEvaluator.fireWindow(of: event, matcher: beyond) == nil)
        #expect(events(beyond, now: 850, list: [event]) == .set([]))
    }

    @Test("eventsKeyPerEvent: zbiór id\ttytuł trwających wydarzeń")
    func eventsKeyPerEvent() {
        let m = CalendarMatcher(name: "x", publishesEvents: true)
        #expect(events(m, now: 810) == .set([element("1", "A", 780)]))
        #expect(events(m, now: 840) == .set([element("2", "B", 840)]))
        #expect(events(m, now: 900) == .set([]))
    }

    @Test("startOffsetNegative: zdarzenie od start - 5 min")
    func startOffsetNegative() {
        let m = CalendarMatcher(name: "x", startOffset: .seconds(-300), publishesEvents: true)
        guard case .set(let on)? = events(m, now: 775), case .set(let off)? = events(m, now: 774) else {
            Issue.record("brak klucza events"); return
        }
        #expect(on.contains(element("1", "A", 780)))
        #expect(!off.contains(element("1", "A", 780)))
    }

    @Test("endOffsetPositive: zdarzenie trwa 10 min po końcu")
    func endOffsetPositive() {
        let m = CalendarMatcher(name: "x", endOffset: .seconds(600), publishesEvents: true)
        guard case .set(let s)? = events(m, now: 845) else { Issue.record("brak klucza events"); return }
        #expect(s.contains(element("1", "A", 780)))
    }

    @Test("nextBoundaryIncludesOffsets")
    func nextBoundaryIncludesOffsets() {
        let early = CalendarMatcher(name: "x", startOffset: .seconds(-300), publishesEvents: true)
        #expect(CalendarEvaluator.nextBoundary(events: abEvents, matchers: [early], filter: .default, now: at(720)) == at(775))
        let late = CalendarMatcher(name: "x", endOffset: .seconds(600), publishesEvents: true)
        let b1 = CalendarEvaluator.nextBoundary(events: abEvents, matchers: [late], filter: .default, now: at(781))
        #expect(b1 == at(840))
        let b2 = CalendarEvaluator.nextBoundary(events: abEvents, matchers: [late], filter: .default, now: at(840))
        #expect(b2 == at(850))
    }

    @Test("ownFilterOverridesGlobal: własny filtr zastępuje globalny")
    func ownFilterOverridesGlobal() {
        let free = [timed("1", "A", 780, 840, availability: .free)]
        var own = CalendarFilter()
        own.excludeFree = false
        let withOwn = CalendarMatcher(name: "x", filter: own)
        let without = CalendarMatcher(name: "y")
        #expect(state(free, [withOwn], now: 800)["calendar.match.x.active"] == true)
        #expect(state(free, [without], now: 800)["calendar.match.y.active"] == false)
        #expect(CalendarEvaluator.matchingEvents(free, matcher: withOwn, filter: .default).count == 1)
        #expect(state(free, [withOwn], now: 800)["calendar.busy"] == false)
    }

    @Test("noEventsKeyByDefault")
    func noEventsKeyByDefault() {
        let m = CalendarMatcher(name: "x")
        #expect(events(m, now: 810) == nil)
        #expect(!CalendarEvaluator.allKeys(matchers: [m]).contains(StateKey("calendar.match.x.events")))
        let p = CalendarMatcher(name: "x", publishesEvents: true)
        #expect(CalendarEvaluator.allKeys(matchers: [p]).contains(StateKey("calendar.match.x.events")))
    }
}

@Suite("EventKitCalendarProvider")
struct EventKitMappingTests {
    @Test("koniec całodniowego (23:59:59) jest zaokrąglany do pełnej minuty")
    func allDayEndRoundsUp() {
        let base = Date(timeIntervalSinceReferenceDate: 600_000_000 - 1)   // minuta - 1 s
        let rounded = EventKitCalendarProvider.roundedUpToMinute(base)
        #expect(rounded == Date(timeIntervalSinceReferenceDate: 600_000_000))
        #expect(EventKitCalendarProvider.roundedUpToMinute(rounded) == rounded)
    }
}
