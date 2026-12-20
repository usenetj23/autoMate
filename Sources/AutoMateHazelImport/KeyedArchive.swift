import Foundation

/// Wartość zdekodowana z archiwum `NSKeyedArchiver` bez znajomości klas aplikacji.
/// Kontenery Foundation (`NSArray`, `NSDictionary`, …) są zamieniane na odpowiadające
/// im wartości Swift; każda inna klasa trafia do `.object` z nazwą i surowymi polami.
public indirect enum ArchiveValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case data(Data)
    case date(Date)
    case array([ArchiveValue])
    case dictionary([String: ArchiveValue])
    case object(className: String, fields: [String: ArchiveValue])

    /// Dostęp po kluczu dla `.object` i `.dictionary`; brak klucza to `nil`,
    /// a zapisana w archiwum wartość pusta (`$null`) to `.null`.
    public subscript(key: String) -> ArchiveValue? {
        switch self {
        case .dictionary(let entries): return entries[key]
        case .object(_, let fields): return fields[key]
        default: return nil
        }
    }

    public var className: String? {
        if case .object(let name, _) = self { return name }
        return nil
    }

    public var arrayValue: [ArchiveValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    public var intValue: Int64? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        if case .double(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var dateValue: Date? {
        if case .date(let value) = self { return value }
        return nil
    }
}

public enum KeyedArchiveError: Error, Equatable {
    case notAnArchive
    case badReference(Int)
    case cycle
    /// Zbyt głębokie albo zbyt duże archiwum (zabezpieczenie przed złośliwym plikiem).
    case tooLarge
}

/// Odwołanie do obiektu w `$objects`: słownik z jednym kluczem `CF$UID` i liczbą.
private func archiveUID(of reference: Any) -> Int? {
    guard let dict = reference as? [String: Any], dict.count == 1,
          let number = dict["CF$UID"] as? Int64, number >= 0 else { return nil }
    return Int(number)
}

/// Dekoder archiwów `NSKeyedArchiver` (pliki `.hazelrules` to binarne plisty
/// z `$archiver`, `$version`, `$top`, `$objects`). Klasy Hazela nie istnieją
/// w tym programie, więc nie ma mowy o `NSKeyedUnarchiver` — czytamy strukturę
/// plista wprost.
public enum KeyedArchive {
    /// Odczytuje archiwum (plist binarny albo XML) i zwraca drzewo wartości z `$top.root`.
    public static func decode(_ data: Data) throws -> ArchiveValue {
        guard let header = loadDictionary(from: data) else { throw KeyedArchiveError.notAnArchive }
        guard let objects = header["$objects"] as? [Any] else { throw KeyedArchiveError.notAnArchive }
        guard let top = header["$top"] as? [String: Any],
              let rootRef = top["root"],
              let rootIndex = archiveUID(of: rootRef) else { throw KeyedArchiveError.notAnArchive }
        var builder = TreeBuilder(objects: objects)
        return try builder.value(at: rootIndex)
    }
}

/// Czytamy plist (binarny albo XML) narzędziem CF, a otrzymane drzewo
/// przeserializujemy do tekstu XML i parsujemy własnym `XMLParser`.
/// CF-owy parser materielizuje słowniki `CF$UID` z powrotem na obiekty
/// `CFKeyedArchiverUID`, których nie widać w Swift; po własnym parszeniu
/// UID zostaje zwykłym słownikiem i to tę postać obsługujemy.
private func loadDictionary(from data: Data) -> [String: Any]? {
    guard let loaded = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let xml = try? PropertyListSerialization.data(fromPropertyList: loaded, format: .xml, options: 0)
    else { return nil }
    return XMLPlistReader.read(xml)
}

// MARK: - Parser tekstu XML plista

/// Minimalny czytelnik plista XML zbudowany na `XMLParser`; wartości buduje
/// wprost jako Swift (Bool, Int64, Double, String, Data, Date, tablice, słowniki).
private final class XMLPlistReader: NSObject, XMLParserDelegate {
    private struct Frame {
        var dictionary: [String: Any]?
        var array: [Any]?
        var pendingKey: String?
    }

    private var stack: [Frame] = []
    private var text = ""
    private var result: Any?
    private var failed = false

    static func read(_ xml: Data) -> [String: Any]? {
        let reader = XMLPlistReader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse(), !reader.failed, let top = reader.result as? [String: Any] else { return nil }
        return top
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        switch elementName {
        case "dict": stack.append(Frame(dictionary: [:], array: nil, pendingKey: nil))
        case "array": stack.append(Frame(dictionary: nil, array: [], pendingKey: nil))
        default: text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "key":
            setPendingKey(text)
        case "dict":
            let entries = stack.popLast()?.dictionary ?? [:]
            emit(entries)
        case "array":
            let items = stack.popLast()?.array ?? []
            emit(items)
        case "string":
            emit(text)
        case "integer":
            if let number = Int64(text) { emit(number) }
            else if let value = Double(text) { emit(value) }
            else { failed = true }
        case "real":
            if let value = Double(text) { emit(value) } else { failed = true }
        case "true":
            emit(true)
        case "false":
            emit(false)
        case "data":
            if let binary = Data(base64Encoded: text, options: .ignoreUnknownCharacters) { emit(binary) }
            else { failed = true }
        case "date":
            if let date = readDate(text) { emit(date) } else { failed = true }
        default:
            break
        }
        text = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failed = true
    }

    private func setPendingKey(_ key: String) {
        guard !stack.isEmpty, stack[stack.count - 1].dictionary != nil else { return }
        stack[stack.count - 1].pendingKey = key
    }

    /// Dokłada gotową wartość do kontenera na wierzchu stosu; na zewnątrz
    /// wszystkiego ląduje tylko wartościowy korzeń.
    private func emit(_ value: Any) {
        guard !stack.isEmpty else {
            result = value
            return
        }
        let top = stack.count - 1
        if stack[top].dictionary != nil {
            let key = stack[top].pendingKey ?? ""
            stack[top].dictionary?[key] = value
            stack[top].pendingKey = nil
        } else {
            stack[top].array?.append(value)
        }
    }

    /// Daty plista to ISO 8601 z possible ułamkami sekund; formatki tworzone na żądanie,
    /// bo `<date>` w archiwach keyed zdarza się rzadko.
    private func readDate(_ raw: String) -> Date? {
        for format in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }
}

// MARK: - Budowanie drzewa z $objects

/// Buduje drzewo wartości z tablicy `$objects`: memoizuje ukończone indeksy
/// (współdzielone odwołanie to nie cykl) i śledzi bieżący stos, żeby cykl
/// dać jako błąd, a nie zawieszenie albo przepełnienie stosu.
private struct TreeBuilder {
    private let objects: [Any]
    private var done: [Int: ArchiveValue] = [:]
    private var active: Set<Int> = []
    private var visits = 0

    /// Granice: archiwa Hazela mają głębokość rzędu kilkunastu poziomów; łańcuch 100 tys. obiektów przepełniłby stos.
    static let maxDepth = 64
    static let maxVisits = 500_000

    init(objects: [Any]) { self.objects = objects }

    mutating func value(at index: Int) throws -> ArchiveValue {
        guard index >= 0, index < objects.count else { throw KeyedArchiveError.badReference(index) }
        if let finished = done[index] { return finished }
        guard !active.contains(index) else { throw KeyedArchiveError.cycle }
        visits += 1
        guard active.count < Self.maxDepth, visits <= Self.maxVisits else { throw KeyedArchiveError.tooLarge }
        active.insert(index)
        defer { active.remove(index) }
        let result = try decode(raw: objects[index])
        done[index] = result
        return result
    }

    /// Element kontenera Foundation to zwykle odwołanie UID; wszystko inne dekodujemy wprost.
    private mutating func resolve(_ reference: Any) throws -> ArchiveValue {
        if let index = archiveUID(of: reference) { return try value(at: index) }
        return try decode(raw: reference)
    }

    private mutating func decode(raw: Any) throws -> ArchiveValue {
        // `Bool` sprawdzamy przed liczbami: wartości z XML-a są typami natywnymi,
        // więc dopasowanie nie pomyli `true` z `1`.
        if let flag = raw as? Bool { return .bool(flag) }
        if let number = raw as? Int64 { return .int(number) }
        if let value = raw as? Double { return .double(value) }
        if let text = raw as? String { return text == "$null" ? .null : .string(text) }
        if let binary = raw as? Data { return .data(binary) }
        if let date = raw as? Date { return .date(date) }
        if let entries = raw as? [String: Any] { return try decode(dictionary: entries) }
        if let items = raw as? [Any] {
            var decoded: [ArchiveValue] = []
            decoded.reserveCapacity(items.count)
            for item in items { decoded.append(try resolve(item)) }
            return .array(decoded)
        }
        throw KeyedArchiveError.notAnArchive
    }

    private mutating func decode(dictionary dict: [String: Any]) throws -> ArchiveValue {
        guard dict["$class"] != nil else { return try plainDictionary(dict) }
        let className = className(of: dict)
        switch className {
        case "NSArray", "NSMutableArray", "NSSet", "NSMutableSet":
            if let items = objectArray(in: dict) { return .array(items) }
        case "NSString", "NSMutableString":
            if case .string(let text)? = field(in: dict, for: "NS.string") { return .string(text) }
        case "NSData", "NSMutableData":
            if case .data(let binary)? = field(in: dict, for: "NS.data") { return .data(binary) }
        case "NSDate":
            if let seconds = numericSeconds(in: dict) { return .date(Date(timeIntervalSinceReferenceDate: seconds)) }
        case "NSDictionary", "NSMutableDictionary":
            if let map = try keyValues(in: dict) { return .dictionary(map) }
        default:
            break
        }
        return try object(className: className, from: dict)
    }

    /// Słownik bez `$class` (nagłówek, zawartość kontenerów Foundation) to zwykły `.dictionary`.
    private mutating func plainDictionary(_ dict: [String: Any]) throws -> ArchiveValue {
        var map: [String: ArchiveValue] = [:]
        for (key, value) in dict { map[key] = try resolve(value) }
        return .dictionary(map)
    }

    private func className(of dict: [String: Any]) -> String {
        guard let classRef = dict["$class"],
              let index = archiveUID(of: classRef),
              index >= 0, index < objects.count else { return "" }
        guard let classDict = objects[index] as? [String: Any],
              let name = classDict["$classname"] as? String else { return "" }
        return name
    }

    private mutating func objectArray(in dict: [String: Any]) -> [ArchiveValue]? {
        guard let items = dict["NS.objects"] as? [Any] else { return nil }
        var decoded: [ArchiveValue] = []
        decoded.reserveCapacity(items.count)
        do {
            for item in items { decoded.append(try resolve(item)) }
        } catch { return nil }
        return decoded
    }

    /// Dekoduje pole obiektu; błąd (np. cykl) idzie dalej tylko na ścieżce `.object`,
    /// a przy kontenerach Foundation oznacza po prostu „kształt się nie zgadza”.
    private mutating func field(in dict: [String: Any], for key: String) -> ArchiveValue? {
        guard let reference = dict[key] else { return nil }
        return try? resolve(reference)
    }

    private mutating func numericSeconds(in dict: [String: Any]) -> Double? {
        switch field(in: dict, for: "NS.time") {
        case .double(let seconds): return seconds
        case .int(let seconds): return Double(seconds)
        default: return nil
        }
    }

    /// `NSDictionary`: klucze muszą dać się zdekodować na napisy; inaczej cały obiekt
    /// wraca jako `.object` z zachowanymi polami.
    private mutating func keyValues(in dict: [String: Any]) throws -> [String: ArchiveValue]? {
        guard let keyRefs = dict["NS.keys"] as? [Any],
              let valueRefs = dict["NS.objects"] as? [Any],
              keyRefs.count == valueRefs.count else { return nil }
        var map: [String: ArchiveValue] = [:]
        for (keyRef, valueRef) in zip(keyRefs, valueRefs) {
            guard case .string(let key)? = try? resolve(keyRef) else { return nil }
            map[key] = try resolve(valueRef)
        }
        return map
    }

    private mutating func object(className: String, from dict: [String: Any]) throws -> ArchiveValue {
        var fields: [String: ArchiveValue] = [:]
        for (key, value) in dict where key != "$class" {
            fields[key] = try resolve(value)
        }
        return .object(className: className, fields: fields)
    }
}
