import AppKit
import EventKit
import Foundation
import AutoMateCore

/// Produkcyjny dostawca oparty o EventKit. Wymaga `NSCalendarsFullAccessUsageDescription`
/// w Info.plist pakietu aplikacji (bez niego `requestFullAccessToEvents` nie wyświetli zgody).
public final class EventKitCalendarProvider: CalendarEventProviding, @unchecked Sendable {
    private let store = EKEventStore()
    private let lock = NSLock()
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    public init() {}

    public func accessStatus() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .denied, .restricted, .writeOnly: .denied
        default: .undetermined
        }
    }

    public func requestAccess() async throws {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return
        case .denied, .restricted, .writeOnly:
            throw SourceError.denied(.calendars)
        default:
            let granted = try await store.requestFullAccessToEvents()
            if !granted { throw SourceError.denied(.calendars) }
        }
    }

    public func events(from: Date, to: Date) -> [CalendarEvent] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).map(Self.convert)
    }

    public func calendars() -> [CalendarInfo] {
        store.calendars(for: .event).map {
            CalendarInfo(
                id: $0.calendarIdentifier, name: $0.title, source: $0.source?.title ?? "",
                colorHex: Self.hex($0.cgColor))
        }
    }

    private static func hex(_ color: CGColor?) -> String? {
        guard let rgb = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = rgb.components, c.count >= 3 else { return nil }
        let v = c.prefix(3).map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", v[0], v[1], v[2])
    }

    public func start(onChange: @escaping @Sendable () -> Void) {
        // Zgoda mogła przyjść przez inną instancję (formularz); magazyn sprzed zgody ma ją odczytać na nowo.
        store.reset()
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let sources: [(NotificationCenter, Notification.Name, AnyObject?)] = [
            (center, .EKEventStoreChanged, store),
            (center, .NSSystemClockDidChange, nil),
            (center, .NSSystemTimeZoneDidChange, nil),
            (center, .NSCalendarDayChanged, nil),
            (workspace, NSWorkspace.didWakeNotification, nil),
        ]
        let tokens = sources.map { center, name, object in
            (center: center, token: center.addObserver(forName: name, object: object, queue: nil) { _ in onChange() })
        }
        // Podmiana pod jednym lockiem: równoległe `start` nie gubi tokenów poprzedniej sesji.
        let previous = lock.withLock {
            defer { observers = tokens }
            return observers
        }
        previous.forEach { $0.center.removeObserver($0.token) }
    }

    public func stop() {
        let current = lock.withLock {
            defer { observers = [] }
            return observers
        }
        current.forEach { $0.center.removeObserver($0.token) }
    }

    private static func convert(_ event: EKEvent) -> CalendarEvent {
        CalendarEvent(
            id: event.eventIdentifier ?? UUID().uuidString,
            title: event.title ?? "",
            location: event.location,
            start: event.startDate,
            end: normalizedEnd(of: event),
            isAllDay: event.isAllDay,
            calendar: event.calendar?.title ?? "",
            calendarID: event.calendar?.calendarIdentifier,
            availability: availability(event.availability),
            participation: participation(of: event),
            isCancelled: event.status == .canceled
        )
    }

    /// EventKit kończy wydarzenia całodniowe o 23:59:59; zaokrąglamy do pełnej minuty, żeby
    /// między dwoma następującymi po sobie dniami nie powstała sekunda „wolnego”.
    static func normalizedEnd(of event: EKEvent) -> Date {
        event.isAllDay ? roundedUpToMinute(event.endDate) : event.endDate
    }

    static func roundedUpToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
    }

    private static func availability(_ value: EKEventAvailability) -> CalendarEvent.Availability {
        switch value {
        case .free: .free
        case .tentative: .tentative
        case .unavailable: .unavailable
        default: .busy
        }
    }

    private static func participation(of event: EKEvent) -> CalendarEvent.Participation {
        guard let me = event.attendees?.first(where: \.isCurrentUser) else { return .none }
        switch me.participantStatus {
        case .accepted: return .accepted
        case .declined: return .declined
        case .tentative: return .tentative
        default: return .none
        }
    }
}
