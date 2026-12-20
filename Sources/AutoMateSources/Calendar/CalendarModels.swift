import Foundation

/// Wydarzenie kalendarza w postaci niezależnej od EventKit (testowalnej bez systemu).
public struct CalendarEvent: Sendable, Equatable {
    public enum Availability: Sendable, Equatable { case busy, free, tentative, unavailable }
    public enum Participation: Sendable, Equatable { case none, accepted, tentative, declined }

    public let id: String
    public let title: String
    public let location: String?
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let calendar: String
    /// Stabilny identyfikator kalendarza; nazwy mogą się powtarzać między kontami.
    public let calendarID: String?
    public let availability: Availability
    public let participation: Participation
    public let isCancelled: Bool

    /// Identyfikator wystąpienia. EventKit daje wszystkim wystąpieniom serii to samo `id`, a stykające się
    /// spotkania cykliczne muszą dać `ended` i `started`, więc liczy się też początek.
    public var occurrenceID: String { "\(id)@\(Int(start.timeIntervalSince1970))" }

    /// Czy kalendarz wydarzenia jest na liście (po nazwie lub identyfikatorze).
    func isIn(_ calendars: Set<String>) -> Bool {
        calendars.contains(calendar) || (calendarID.map(calendars.contains) ?? false)
    }

    public init(
        id: String, title: String, location: String? = nil, start: Date, end: Date,
        isAllDay: Bool = false, calendar: String, calendarID: String? = nil,
        availability: Availability = .busy, participation: Participation = .none,
        isCancelled: Bool = false
    ) {
        self.id = id
        self.title = title
        self.location = location
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.calendarID = calendarID
        self.availability = availability
        self.participation = participation
        self.isCancelled = isCancelled
    }
}

/// Filtr globalny: które wydarzenia w ogóle są brane pod uwagę.
public struct CalendarFilter: Sendable, Equatable {
    public var excludeAllDay = true
    public var excludeDeclined = true
    public var excludeCancelled = true
    public var excludeFree = true
    /// `nil` = wszystkie kalendarze.
    public var calendars: Set<String>?

    public static let `default` = CalendarFilter()

    public init() {}

    /// `allowingFree`: dopasowanie z `includeFree` pomija wyłącznie odrzucanie wydarzeń „wolny”.
    func accepts(_ event: CalendarEvent, allowingFree: Bool = false) -> Bool {
        if excludeAllDay && event.isAllDay { return false }
        if excludeDeclined && event.participation == .declined { return false }
        if excludeCancelled && event.isCancelled { return false }
        if excludeFree && !allowingFree && event.availability == .free { return false }
        if let calendars, !event.isIn(calendars) { return false }
        return true
    }
}

/// Nazwane dopasowanie: wszystkie podane kryteria muszą być spełnione (AND).
/// Publikuje `calendar.match.<name>.*`.
public struct CalendarMatcher: Sendable, Equatable {
    public let name: String
    public let titleContains: String?
    public let titleRegex: String?
    public let locationContains: String?
    public let minDuration: Duration?
    public let maxDuration: Duration?
    public let calendars: Set<String>?
    /// Uwzględnia wydarzenia o dostępności „wolny” (np. iCloud na macOS nie pozwala jej
    /// ustawić). Dotyczy tylko tego dopasowania; `calendar.busy` nadal ich nie liczy.
    public let includeFree: Bool
    /// Zapas czasu przed startem, w którym `upcoming` jest prawdą. `nil` = brak klucza.
    public let lead: Duration?
    /// Przesunięcie początku okna zdarzenia `events` (ujemne = wcześniej).
    public let startOffset: Duration
    /// Przesunięcie końca okna zdarzenia `events` (dodatnie = później).
    public let endOffset: Duration
    /// Własny filtr zastępujący globalny dla tego dopasowania; `nil` = filtr globalny.
    public let filter: CalendarFilter?
    /// Publikuje `calendar.match.<name>.events` (zbiór `"id\ttytuł"` per wydarzenie).
    public let publishesEvents: Bool

    public init(
        name: String, titleContains: String? = nil, titleRegex: String? = nil,
        locationContains: String? = nil, minDuration: Duration? = nil,
        maxDuration: Duration? = nil, calendars: Set<String>? = nil, includeFree: Bool = false,
        lead: Duration? = nil, startOffset: Duration = .zero, endOffset: Duration = .zero,
        filter: CalendarFilter? = nil, publishesEvents: Bool = false
    ) {
        self.name = name
        self.titleContains = titleContains
        self.titleRegex = titleRegex
        self.locationContains = locationContains
        self.minDuration = minDuration
        self.maxDuration = maxDuration
        self.calendars = calendars
        self.includeFree = includeFree
        self.lead = lead
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.filter = filter
        self.publishesEvents = publishesEvents
    }

    func matches(_ event: CalendarEvent) -> Bool {
        if let titleContains, !event.title.localizedCaseInsensitiveContains(titleContains) { return false }
        if let titleRegex,
           event.title.range(of: titleRegex, options: [.regularExpression, .caseInsensitive]) == nil {
            return false
        }
        if let locationContains {
            guard let location = event.location,
                  location.localizedCaseInsensitiveContains(locationContains) else { return false }
        }
        let length = event.end.timeIntervalSince(event.start)
        if let minDuration, length < minDuration.seconds { return false }
        if let maxDuration, length > maxDuration.seconds { return false }
        if let calendars, !event.isIn(calendars) { return false }
        return true
    }
}

extension Duration {
    var seconds: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// Kalendarz użytkownika (do wyboru w GUI).
public struct CalendarInfo: Sendable, Hashable {
    public let id: String
    public let name: String
    public let source: String
    public let colorHex: String?

    public init(id: String, name: String, source: String, colorHex: String? = nil) {
        self.id = id
        self.name = name
        self.source = source
        self.colorHex = colorHex
    }
}
