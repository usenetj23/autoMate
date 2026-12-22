import Foundation
import AutoMateCore

/// Termin przypomnienia: konkretna chwila albo data w strefie, w której akurat jest Mac.
public enum ReminderDue: Hashable, Sendable {
    case moment(Date)
    /// Rok, miesiąc i dzień, opcjonalnie godzina i minuta; bez godziny wybiera ją wyzwalacz.
    case local(DateComponents)

    func date(dayMinutes: Int, calendar: Calendar) -> Date? {
        switch self {
        case .moment(let date): return date
        case .local(let parts):
            let minutes = parts.hour.map { $0 * 60 + (parts.minute ?? 0) } ?? dayMinutes
            return calendar.date(from: DateComponents(
                year: parts.year, month: parts.month, day: parts.day, hour: minutes / 60, minute: minutes % 60))
        }
    }

    /// Znacznik wystąpienia niezależny od strefy, w której jest Mac: po podróży ten sam termin to nadal ten sam element.
    var stamp: String {
        switch self {
        case .moment(let date): "\(Int(date.timeIntervalSince1970))"
        case .local(let parts):
            "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)" + (parts.hour.map { "T\($0):\(parts.minute ?? 0)" } ?? "")
        }
    }
}

public struct ReminderItem: Hashable, Sendable {
    public var id: String
    public var title: String
    public var listID: String
    public var listName: String
    public var due: ReminderDue?
    /// `nil` także dla ukończonych w kliencie, który daty nie zapisał.
    public var completedAt: Date?
    public var createdAt: Date?

    public init(
        id: String, title: String, listID: String, listName: String, due: ReminderDue? = nil, completedAt: Date? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.listID = listID
        self.listName = listName
        self.due = due
        self.completedAt = completedAt
        self.createdAt = createdAt
    }
}

public struct ReminderBatch: Equatable, Sendable {
    public var open: [ReminderItem]
    public var completed: [ReminderItem]
    public init(open: [ReminderItem] = [], completed: [ReminderItem] = []) {
        self.open = open
        self.completed = completed
    }
}

/// Czego szuka jeden wyzwalacz: listy (`id`; puste = każda) i godzina dla terminów bez godziny (minuty od północy).
public struct ReminderMatch: Hashable, Sendable {
    public let name: String
    public let lists: Set<String>
    public let dayMinutes: Int
    public init(name: String, lists: Set<String> = [], dayMinutes: Int = 9 * 60) {
        self.name = name
        self.lists = lists
        self.dayMinutes = dayMinutes
    }

    public var dueKey: StateKey { StateKey("reminders.\(name).due") }
    public var completedKey: StateKey { StateKey("reminders.\(name).completed") }

    func covers(_ item: ReminderItem) -> Bool { lists.isEmpty || lists.contains(item.listID) }
}

/// Element zbiorów `due` i `completed`: `klucz\tlista\ttytuł`. Klucz wskazuje wystąpienie (przypomnienie i jego termin albo
/// chwilę ukończenia), więc przełożone i cykliczne przypomnienie to nowy element.
public struct ReminderElement: Hashable, Sendable {
    public let key: String
    public let list: String
    public let title: String
    public init(key: String, list: String, title: String) {
        self.key = key
        self.list = list
        self.title = title
    }

    public var encoded: String { "\(key)\t\(list.replacingOccurrences(of: "\t", with: " "))\t\(title)" }

    public static func decode(_ text: String) -> ReminderElement? {
        let parts = text.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        return ReminderElement(key: parts[0], list: parts[1], title: parts[2])
    }
}
