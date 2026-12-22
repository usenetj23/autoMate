import Foundation
import AutoMateCore

/// Czysta logika źródła przypomnień: co już ogłoszono i co wynika z kolejnego odczytu.
///
/// Raz ogłoszony element zostaje w zbiorze przez `lookback`, nawet gdy zniknie z odczytu: chwilowy brak konta iCloud
/// albo pusta odpowiedź nie mogą po powrocie odpalić wyzwalaczy jeszcze raz.
struct ReminderMemory: Sendable {
    /// Jak daleko wstecz sięgają terminy i ukończenia: tyle zaległości (Mac spał, synchronizacja się spóźniła) jeszcze odpala.
    static let lookback: TimeInterval = 7 * 86_400

    private struct Entry: Sendable {
        let element: String
        let itemID: String
        let at: Date
        let isUndated: Bool
    }

    private let matches: [ReminderMatch]
    private let calendar: Calendar
    private var due: [String: [String: Entry]] = [:]
    private var completed: [String: [String: Entry]] = [:]
    private var open: [ReminderItem] = []
    private var isLoaded = false

    init(matches: [ReminderMatch], calendar: Calendar) {
        self.matches = matches
        self.calendar = calendar
    }

    var openIDs: Set<String> { Set(open.map(\.id)) }

    /// Pusty przed pierwszym udanym odczytem: zbiór, który dopiero się wypełnia, wyglądałby jak seria nowych zdarzeń.
    var state: [StateKey: StateValue] {
        guard isLoaded else { return [:] }
        return matches.reduce(into: [:]) { state, match in
            state[match.dueKey] = .set(Set((due[match.name] ?? [:]).values.map(\.element)))
            state[match.completedKey] = .set(Set((completed[match.name] ?? [:]).values.map(\.element)))
        }
    }

    func nextDue(after now: Date) -> Date? {
        matches.flatMap { match in
            open.filter(match.covers).compactMap { $0.due?.date(dayMinutes: match.dayMinutes, calendar: calendar) }
        }.filter { $0 > now }.min()
    }

    func merging(_ batch: ReminderBatch, now: Date) -> ReminderMemory {
        let cutoff = now.addingTimeInterval(-Self.lookback)
        let reopened = Set(batch.open.map(\.id))
        var next = self
        next.open = batch.open
        next.isLoaded = true
        for match in matches {
            next.due[match.name] = (due[match.name] ?? [:]).filter { $0.value.at > cutoff }
                .merging(dueEntries(batch.open, match, from: cutoff, to: now)) { known, _ in known }
            let known = (completed[match.name] ?? [:]).filter {
                $0.value.at > cutoff && !($0.value.isUndated && reopened.contains($0.value.itemID))
            }
            let undated = Set(known.values.filter(\.isUndated).map(\.itemID))
            // Data ukończenia, która dotarła po ogłoszeniu bez daty, to wciąż to samo ukończenie.
            let fresh = batch.completed.filter { !undated.contains($0.id) }
            next.completed[match.name] = known.merging(completedEntries(fresh, match, from: cutoff, now: now)) { known, _ in known }
        }
        return next
    }

    private func dueEntries(_ items: [ReminderItem], _ match: ReminderMatch, from cutoff: Date, to now: Date) -> [String: Entry] {
        items.filter(match.covers).reduce(into: [:]) { entries, item in
            guard let due = item.due, let at = due.date(dayMinutes: match.dayMinutes, calendar: calendar), at > cutoff, at <= now else { return }
            // Dodane już po swoim terminie (np. „dziś” wpisane po południu): termin nie nadszedł, tylko był w przeszłości.
            if let created = item.createdAt, created > at { return }
            let key = "\(item.id)@\(due.stamp)"
            entries[key] = Self.entry(key, item, at: at, isUndated: false)
        }
    }

    private func completedEntries(_ items: [ReminderItem], _ match: ReminderMatch, from cutoff: Date, now: Date) -> [String: Entry] {
        items.filter(match.covers).reduce(into: [:]) { entries, item in
            let at = item.completedAt ?? now
            guard at > cutoff else { return }
            let key = item.completedAt.map { "\(item.id)@\(Int($0.timeIntervalSince1970))" } ?? item.id
            entries[key] = Self.entry(key, item, at: at, isUndated: item.completedAt == nil)
        }
    }

    private static func entry(_ key: String, _ item: ReminderItem, at: Date, isUndated: Bool) -> Entry {
        Entry(element: ReminderElement(key: key, list: item.listName, title: item.title).encoded, itemID: item.id, at: at, isUndated: isUndated)
    }
}
