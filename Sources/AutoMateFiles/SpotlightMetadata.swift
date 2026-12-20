import CoreServices
import Foundation

/// Wartość atrybutu Spotlight odczytana dla pliku.
public enum MetadataValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case date(Date)
    case bool(Bool)
    case list([String])

    /// Postać tekstowa do porównań (liczby całkowite bez „.0”, daty ISO 8601).
    public var texts: [String] {
        switch self {
        case .string(let s): [s]
        case .number(let n): [n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)]
        case .date(let d): [ISO8601DateFormatter().string(from: d)]
        case .bool(let b): [b ? "true" : "false"]
        case .list(let items): items
        }
    }

    public var isEmpty: Bool {
        switch self {
        case .string(let s): s.isEmpty
        case .list(let l): l.isEmpty
        default: false
        }
    }
}

public protocol MetadataReading: Sendable {
    func value(at path: String, key: String) -> MetadataValue?
}

/// Odczyt przez `MDItem` (indeks Spotlight); `nil`, gdy plik nie jest zaindeksowany albo nie ma takiego atrybutu.
public struct SystemMetadataReader: MetadataReading {
    public init() {}

    public func value(at path: String, key: String) -> MetadataValue? {
        guard let item = MDItemCreate(nil, path as CFString), let raw = MDItemCopyAttribute(item, key as CFString) else { return nil }
        if let boolean = raw as? Bool, CFGetTypeID(raw) == CFBooleanGetTypeID() { return .bool(boolean) }
        if let number = raw as? NSNumber { return .number(number.doubleValue) }
        if let string = raw as? String { return .string(string) }
        if let date = raw as? Date { return .date(date) }
        if let list = raw as? [Any] { return .list(list.map { "\($0)" }) }
        return .string("\(raw)")
    }
}

/// Atrybut Spotlight z nazwą i opisem w języku systemu (do listy wyboru „Inny…”).
public struct SpotlightAttribute: Equatable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var name: String
    public var details: String
}

public enum SpotlightCatalog {
    /// Wszystkie atrybuty schematu Spotlight, które mają nazwę wyświetlaną; posortowane po nazwie.
    public static func attributes() -> [SpotlightAttribute] {
        let keys = (MDSchemaCopyAllAttributes() as? [String]) ?? []
        return keys.compactMap { key -> SpotlightAttribute? in
            guard let name = MDSchemaCopyDisplayNameForAttribute(key as CFString) as String?, !name.isEmpty else { return nil }
            let details = (MDSchemaCopyDisplayDescriptionForAttribute(key as CFString) as String?) ?? ""
            return SpotlightAttribute(key: key, name: name, details: details)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
