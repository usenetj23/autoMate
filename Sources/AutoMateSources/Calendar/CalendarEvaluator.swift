import Foundation
import AutoMateCore

/// Czysta logika: wydarzenia + dopasowania + "teraz" → klucze stanu i najbliższa granica zmiany.
public enum CalendarEvaluator {
    public static let busyKey: StateKey = "calendar.busy"

    public static func key(_ matcher: CalendarMatcher, _ suffix: String) -> StateKey {
        StateKey("calendar.match.\(matcher.name).\(suffix)")
    }

    /// Wszystkie klucze, które źródło może opublikować (do usuwania nieobecnych).
    public static func allKeys(matchers: [CalendarMatcher]) -> Set<StateKey> {
        var keys: Set<StateKey> = [busyKey]
        for m in matchers {
            keys.formUnion([key(m, "active"), key(m, "titles"), key(m, "location"), key(m, "end")])
            if m.lead != nil { keys.insert(key(m, "upcoming")) }
            if m.publishesEvents { keys.insert(key(m, "events")) }
        }
        return keys
    }

    public static func state(
        events: [CalendarEvent], matchers: [CalendarMatcher], filter: CalendarFilter, now: Date
    ) -> [StateKey: StateValue] {
        let candidates = events.filter { filter.accepts($0) }
        var state: [StateKey: StateValue] = [busyKey: .bool(candidates.contains { isActive($0, at: now) })]

        for m in matchers {
            let matching = matchingEvents(events, matcher: m, filter: filter)
            let active = matching.filter { isActive($0, at: now) }.sorted { $0.start < $1.start }
            state[key(m, "active")] = .bool(!active.isEmpty)
            state[key(m, "titles")] = .set(Set(active.map(\.title)))
            if let location = active.compactMap(\.location).first(where: { !$0.isEmpty }) {
                state[key(m, "location")] = .string(location)
            }
            if let end = active.map(\.end).max() { state[key(m, "end")] = .date(end) }
            if m.publishesEvents {
                let inWindow = matching.filter { isInWindow($0, matcher: m, at: now) }
                state[key(m, "events")] = .set(Set(inWindow.map { "\($0.occurrenceID)\t\($0.title)" }))
            }
            if let lead = m.lead {
                let window = lead.seconds
                state[key(m, "upcoming")] = .bool(matching.contains {
                    $0.start > now && $0.start.timeIntervalSince(now) <= window
                })
            }
        }
        return state
    }

    /// Wydarzenia pasujące do dopasowania (filtr własny dopasowania ma pierwszeństwo przed
    /// `filter`). Jedyne źródło prawdy dla stanu i podglądu w GUI.
    public static func matchingEvents(
        _ events: [CalendarEvent], matcher: CalendarMatcher, filter: CalendarFilter
    ) -> [CalendarEvent] {
        let effective = matcher.filter ?? filter
        return events.filter { effective.accepts($0, allowingFree: matcher.includeFree) && matcher.matches($0) }
    }

    /// Przedział, w którym wydarzenie „trwa” z punktu widzenia wyzwalacza: `started` odpala na jego początku,
    /// `ended` na końcu. `nil`, gdy przesunięcia nie zostawiają żadnej chwili i demon nic nie odpali. Wspólne dla
    /// demona i podglądu „Najbliższe”.
    public static func fireWindow(of event: CalendarEvent, matcher: CalendarMatcher) -> (start: Date, end: Date)? {
        let start = event.start.addingTimeInterval(matcher.startOffset.seconds)
        let end = event.end.addingTimeInterval(matcher.endOffset.seconds)
        return start < end ? (start, end) : nil
    }

    private static func isInWindow(_ event: CalendarEvent, matcher: CalendarMatcher, at now: Date) -> Bool {
        guard let window = fireWindow(of: event, matcher: matcher) else { return false }
        return window.start <= now && now < window.end
    }

    /// Najbliższy moment po `now`, w którym wynik `state` może się zmienić.
    public static func nextBoundary(
        events: [CalendarEvent], matchers: [CalendarMatcher], filter: CalendarFilter, now: Date
    ) -> Date? {
        var points: [Date] = []
        for event in events.filter({ filter.accepts($0) }) {
            points += [event.start, event.end]
        }
        for m in matchers {
            for event in matchingEvents(events, matcher: m, filter: filter) {
                points += [event.start, event.end]
                // Przesunięcia dotyczą wyłącznie klucza `events`.
                if m.publishesEvents {
                    points += [event.start.addingTimeInterval(m.startOffset.seconds),
                               event.end.addingTimeInterval(m.endOffset.seconds)]
                }
                if let lead = m.lead { points.append(event.start.addingTimeInterval(-lead.seconds)) }
            }
        }
        return points.filter { $0 > now }.min()
    }

    private static func isActive(_ event: CalendarEvent, at now: Date) -> Bool {
        event.start <= now && now < event.end
    }
}
