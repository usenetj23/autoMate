import Foundation

public enum ConditionOperator: String, CaseIterable, Sendable, Codable {
    case equals, contains, beginsWith, endsWith, matchesRegex
    case greaterThan, lessThan
    /// Data w ciągu ostatnich N jednostek (także „nie w ciągu” przez negację warunku).
    case inLast
    case isToday
    /// Data późniejsza niż data ostatniego dopasowania tej reguły (Hazel: „is after date last matched”): plik „nowy od ostatniego razu”.
    case isAfterLastMatched
    case isBefore, isAfter
    /// Zgodność z typem UTI (`public.image` pasuje też do `public.jpeg`).
    case conformsTo
    case isEmpty
    case isTrue
    /// „Treść zawiera pole” (AI na urządzeniu): wartość to opis pola.
    case containsField
    /// Współrzędne zdjęcia leżą w podanym promieniu od punktu.
    case withinRadius
}

public enum ConditionValue: Equatable, Sendable, Codable {
    case none
    case text(String)
    /// Rozmiar w bajtach albo numer etykiety, zależnie od atrybutu.
    case number(Int64)
    case duration(RelativeDuration)
    case date(Date)
    /// Punkt i promień (metry) dla `withinRadius`.
    case location(latitude: Double, longitude: Double, radiusMeters: Double)
}

/// Pojedynczy warunek. „Nie” (`negated`) odwraca wynik, więc operatory są tylko pozytywne („zawiera”, a „nie zawiera” to negacja).
public struct Condition: Equatable, Sendable, Codable {
    public var attribute: FileAttribute
    public var op: ConditionOperator
    public var value: ConditionValue
    public var negated: Bool
    /// Klucz atrybutu Spotlight dla `FileAttribute.other` (np. `kMDItemDurationSeconds`); dla pozostałych atrybutów `nil`.
    public var key: String?

    public init(_ attribute: FileAttribute, _ op: ConditionOperator, _ value: ConditionValue = .none, negated: Bool = false, key: String? = nil) {
        self.key = key
        self.attribute = attribute
        self.op = op
        self.value = value
        self.negated = negated
    }
}

public enum GroupMode: String, CaseIterable, Sendable, Codable {
    /// Wszystkie warunki grupy muszą pasować (pusta grupa pasuje zawsze: Hazel „zawsze”).
    case all
    /// Którykolwiek (pusta grupa nie pasuje).
    case any
    /// Żaden.
    case none
}

/// Drzewo warunków: liść albo grupa (zagnieżdżanie jak w Hazelu).
public indirect enum ConditionNode: Equatable, Sendable, Codable {
    case leaf(Condition)
    case group(GroupMode, [ConditionNode])

    /// Maksymalna głębokość zagnieżdżenia (ochrona edytora i ewaluatora).
    public static let maxDepth = 8

    public var depth: Int {
        switch self {
        case .leaf: 1
        case .group(_, let children): 1 + (children.map(\.depth).max() ?? 0)
        }
    }

    /// Wszystkie warunki-liście w kolejności.
    public var leaves: [Condition] {
        switch self {
        case .leaf(let condition): [condition]
        case .group(_, let children): children.flatMap(\.leaves)
        }
    }

    /// Reguła „zawsze”: pusta grupa `all`.
    public static var always: ConditionNode { .group(.all, []) }
}
