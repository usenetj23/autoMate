import AppKit
import EventKit
import Foundation
import AutoMateCore

/// Produkcyjny dostawca oparty o EventKit. Wymaga `NSRemindersFullAccessUsageDescription` w Info.plist.
public final class EventKitReminderProvider: ReminderProviding, @unchecked Sendable {
    private let store = EKEventStore()
    private let lock = NSLock()
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    public init() {}

    public func accessStatus() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .denied, .restricted, .writeOnly: .denied
        default: .undetermined
        }
    }

    public func requestAccess() async throws {
        switch accessStatus() {
        case .granted: return
        case .denied: throw SourceError.denied(.reminders)
        case .undetermined:
            if !(try await store.requestFullAccessToReminders()) { throw SourceError.denied(.reminders) }
        }
    }

    public func lists() -> [CalendarInfo] {
        store.calendars(for: .reminder).map {
            CalendarInfo(id: $0.calendarIdentifier, name: $0.title, source: $0.source?.title ?? "")
        }
    }

    public func fetch(completedSince: Date, knownOpen: Set<String>) async -> ReminderBatch? {
        guard let open = await items(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)),
              let completed = await items(store.predicateForCompletedReminders(
                withCompletionDateStarting: completedSince, ending: nil, calendars: nil))
        else { return nil }
        let missing = knownOpen.subtracting(open.map(\.id)).subtracting(completed.map(\.id))
        let undated = missing.compactMap { id -> ReminderItem? in
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, reminder.isCompleted else { return nil }
            return Self.convert(reminder)
        }
        return ReminderBatch(open: open, completed: completed + undated)
    }

    public func start(onChange: @escaping @Sendable () -> Void) {
        store.reset()                                     // zgoda mogła przyjść przez inną instancję (formularz)
        let center = NotificationCenter.default
        let sources: [(NotificationCenter, Notification.Name, AnyObject?)] = [
            (center, .EKEventStoreChanged, store),
            (center, .NSSystemClockDidChange, nil),
            (center, .NSSystemTimeZoneDidChange, nil),
            (center, .NSCalendarDayChanged, nil),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification, nil),
        ]
        let tokens = sources.map { center, name, object in
            (center: center, token: center.addObserver(forName: name, object: object, queue: nil) { _ in onChange() })
        }
        replaceObservers(with: tokens)
    }

    public func stop() { replaceObservers(with: []) }

    private func replaceObservers(with tokens: [(center: NotificationCenter, token: any NSObjectProtocol)]) {
        let previous = lock.withLock {
            defer { observers = tokens }
            return observers
        }
        previous.forEach { $0.center.removeObserver($0.token) }
    }

    /// `EKReminder` nie jest `Sendable`, więc zamiana na `ReminderItem` dzieje się w zwrotce.
    private func items(_ predicate: NSPredicate) async -> [ReminderItem]? {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders?.map(Self.convert))
            }
        }
    }

    private static func convert(_ reminder: EKReminder) -> ReminderItem {
        ReminderItem(
            id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
            listID: reminder.calendar?.calendarIdentifier ?? "", listName: reminder.calendar?.title ?? "",
            due: reminder.dueDateComponents.flatMap(due), completedAt: reminder.completionDate, createdAt: reminder.creationDate)
    }

    static func due(_ components: DateComponents) -> ReminderDue? {
        guard components.year != nil, components.month != nil, components.day != nil else { return nil }
        if components.hour != nil, let zone = components.timeZone {
            var calendar = components.calendar ?? Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(from: components).map { .moment($0) }
        }
        return .local(DateComponents(
            year: components.year, month: components.month, day: components.day, hour: components.hour, minute: components.minute))
    }
}
