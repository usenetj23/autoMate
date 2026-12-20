import AutoMateCore
import Foundation

public enum PatternRenderError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingDate(String)
    case missingField(String)
    case invalidPattern(String)
    case invalidName(String)

    public var description: String {
        switch self {
        case .missingDate(let which): L("Brak daty (\(which)) potrzebnej do wzorca.")
        case .missingField(let name): L("Brak pola „\(name)” potrzebnego do wzorca (nie wyodrębniono go z treści pliku).")
        case .invalidPattern(let message): message
        case .invalidName(let message): message
        }
    }
}

/// Podstawia tokeny wzorca (`FilePattern`) wartościami z pliku i zegara.
public struct PatternRenderer: Sendable {
    public var calendar: Calendar
    public var locale: Locale

    public init(calendar: Calendar = .current, locale: Locale = .current) {
        self.calendar = calendar
        self.locale = locale
    }

    /// `counter` to numer dla tokenu `{counter}` (planista wybiera najmniejszy wolny).
    public func render(_ pattern: FilePattern, for snapshot: FileSnapshot, now: Date, counter: Int = 1) throws -> String {
        guard let segments = pattern.segments else { throw PatternRenderError.invalidPattern(L("Niepoprawny wzorzec „\(pattern.raw)”.")) }
        var out = ""
        for segment in segments {
            switch segment {
            case .literal(let text): out += text
            case .token(let name): out += try value(of: name, snapshot, now, counter)
            }
        }
        return out
    }

    private func value(of token: String, _ snapshot: FileSnapshot, _ now: Date, _ counter: Int) throws -> String {
        switch token {
        case "name": return snapshot.name
        case "extension": return snapshot.fileExtension
        case "fileName": return snapshot.fileName
        case "counter": return String(counter)
        case "gps.city", "gps.area", "gps.country":
            guard let place = snapshot.place else { throw PatternRenderError.missingField(L("nazwa miejsca zdjęcia (włącz nazwy miejsc w Ustawieniach)")) }
            let raw = token == "gps.city" ? place.city : (token == "gps.area" ? place.area : place.country)
            let clean = FieldValue.sanitized(raw)
            guard !clean.isEmpty else { throw PatternRenderError.missingField(L("nazwa miejsca zdjęcia")) }
            return clean
        case "gps.lat", "gps.lon":
            guard let gps = snapshot.gps else { throw PatternRenderError.missingField(L("lokalizacja zdjęcia")) }
            return String(format: "%.2f", token == "gps.lat" ? gps.latitude : gps.longitude)           // ~1 km: grupuje zdjęcia z jednego miejsca
        default: break
        }
        if FilePattern.isFieldToken(token) {
            let name = String(token.dropFirst(6))
            let clean = snapshot.fields[name].map(FieldValue.sanitized) ?? ""
            guard !clean.isEmpty else { throw PatternRenderError.missingField(name) }
            return clean
        }
        var rest = token
        var date: Date?
        var label = L("utworzenia")
        if rest.hasPrefix("added.") { rest.removeFirst(6); date = snapshot.dateAdded; label = L("dodania") }
        else if rest.hasPrefix("modified.") { rest.removeFirst(9); date = snapshot.dateModified; label = L("modyfikacji") }
        else if rest.hasPrefix("taken.") { rest.removeFirst(6); date = snapshot.dateTaken; label = L("zrobienia zdjęcia") }
        else if rest.hasPrefix("now.") { rest.removeFirst(4); date = now; label = L("bieżąca") }
        else { date = snapshot.dateCreated }
        guard FilePattern.dateFields.contains(rest) else { throw PatternRenderError.invalidPattern(L("Nieznany token {\(token)}.")) }
        guard let date else { throw PatternRenderError.missingDate(label) }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        switch rest {
        case "year": return String(format: "%04d", parts.year ?? 0)
        case "month": return two(parts.month)
        case "day": return two(parts.day)
        case "hour": return two(parts.hour)
        case "minute": return two(parts.minute)
        case "second": return two(parts.second)
        case "monthName": return formatted(date, "LLLL")
        default: return formatted(date, "EEEE")                                           // weekday
        }
    }

    private func formatted(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    // MARK: - Nazwy i ścieżki

    /// Katalog docelowy: `~` rozwinięte, ścieżka ustandaryzowana (bez `.` i podwójnych ukośników).
    public func renderDestination(_ pattern: FilePattern, for snapshot: FileSnapshot, now: Date) throws -> String {
        let raw = try render(pattern, for: snapshot, now: now)
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw PatternRenderError.invalidPattern(L("Ścieżka docelowa nie jest bezwzględna: „\(expanded)”.")) }
        return (expanded as NSString).standardizingPath
    }

    /// Nowa nazwa pliku; sprawdza to, co system by odrzucił albo przeniósł poza katalog.
    public func renderName(_ pattern: FilePattern, for snapshot: FileSnapshot, now: Date, counter: Int = 1) throws -> String {
        let name = try render(pattern, for: snapshot, now: now, counter: counter)
        if let problem = Self.nameProblem(name) { throw PatternRenderError.invalidName(problem) }
        return name
    }

    static func nameProblem(_ name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." { return L("Nowa nazwa jest pusta albo specjalna („\(name)”).") }
        if name.contains("/") || name.contains(":") || name.contains("\0") { return L("Nowa nazwa „\(name)” zawiera niedozwolony znak.") }
        if name.hasSuffix(".") { return L("Nowa nazwa „\(name)” kończy się kropką.") }
        if name.utf8.count > 255 { return L("Nowa nazwa jest za długa (najwyżej 255 bajtów).") }
        return nil
    }

    /// Nazwa z numerem jak w Finderze: `plik 2.txt`, `Folder 3`.
    static func numbered(_ fileName: String, _ number: Int) -> String {
        let ext = (fileName as NSString).pathExtension
        let base = ext.isEmpty ? fileName : String(fileName.dropLast(ext.count + 1))
        return ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
    }
}
