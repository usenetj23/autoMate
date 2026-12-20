import AutoMateCore
import Foundation

/// Wzorzec tekstu z tokenami w klamrach: ścieżka docelowa (`~/Archiwum/{year}/{month}`) albo nowa nazwa (`{name}-{counter}`).
///
/// Tokeny: `name`, `extension`, `fileName`, `counter` oraz pola dat `year`, `month`, `monthName`, `day`, `hour`, `minute`, `second`,
/// `weekday` z jednego z czterech źródeł: bez przedrostka = data utworzenia pliku, `added.` = dodania do folderu,
/// `modified.` = modyfikacji, `now.` = chwila wykonania akcji (np. `{now.year}`).
public struct FilePattern: Equatable, Hashable, Sendable, Codable {
    public enum Segment: Equatable, Sendable {
        case literal(String)
        case token(String)
    }

    public static let dateFields = ["year", "month", "monthName", "day", "hour", "minute", "second", "weekday"]
    public static let dateSources = ["", "added.", "modified.", "taken.", "now."]
    public static let baseTokens: Set<String> = ["name", "extension", "fileName", "counter", "gps.lat", "gps.lon", "gps.city", "gps.area", "gps.country"]

    /// Wszystkie dozwolone nazwy tokenów.
    public static let knownTokens: Set<String> = {
        var all = baseTokens
        for source in dateSources { for field in dateFields { all.insert(source + field) } }
        return all
    }()

    /// `{field.<nazwa>}`: wartość pola wyodrębnionego z treści pliku (zob. `FileAttribute.contentField`).
    static func isFieldToken(_ token: String) -> Bool { token.hasPrefix("field.") && FieldValue.isValidName(String(token.dropFirst(6))) }

    public let raw: String

    public init(_ raw: String) { self.raw = raw }

    /// Rozbicie na części. `nil`, gdy klamry są niedopasowane albo token jest pusty.
    public var segments: [Segment]? {
        var out: [Segment] = []
        var literal = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            let character = raw[index]
            if character == "{" {
                guard let close = raw[index...].firstIndex(of: "}") else { return nil }
                let name = String(raw[raw.index(after: index)..<close])
                guard !name.isEmpty, !name.contains("{") else { return nil }
                if !literal.isEmpty { out.append(.literal(literal)); literal = "" }
                out.append(.token(name))
                index = raw.index(after: close)
            } else if character == "}" {
                return nil
            } else {
                literal.append(character)
                index = raw.index(after: index)
            }
        }
        if !literal.isEmpty { out.append(.literal(literal)) }
        return out
    }

    public var tokens: [String] {
        (segments ?? []).compactMap { if case .token(let name) = $0 { name } else { nil } }
    }

    /// Wspólne błędy wzorca (składnia, nieznane tokeny).
    private var syntaxProblem: String? {
        guard !raw.isEmpty else { return L("Wzorzec nie może być pusty.") }
        guard segments != nil else { return L("Niepoprawny wzorzec „\(raw)”: niedopasowane klamry albo pusty token.") }
        if let unknown = tokens.first(where: { !Self.knownTokens.contains($0) && !Self.isFieldToken($0) }) {
            return L("Nieznany token {\(unknown)} we wzorcu „\(raw)”.")
        }
        return nil
    }

    /// Wzorzec ścieżki docelowej: bezwzględna (`/…`) albo od katalogu domowego (`~/…`), bez cofania (`..`).
    public var destinationProblem: String? {
        if let problem = syntaxProblem { return problem }
        guard raw.hasPrefix("/") || raw.hasPrefix("~/") || raw == "~" else {
            return L("Ścieżka docelowa musi być bezwzględna (zaczynać się od / albo ~/): „\(raw)”.")
        }
        if raw.split(separator: "/").contains("..") { return L("Ścieżka docelowa nie może zawierać „..”: „\(raw)”.") }
        return nil
    }

    /// Wzorzec nowej nazwy pliku: bez `/` (przeniósłby plik poza katalog) i bez końcowej kropki (nazwa nieużywalna w Finderze).
    public var nameProblem: String? {
        if let problem = syntaxProblem { return problem }
        let literals = (segments ?? []).compactMap { if case .literal(let text) = $0 { text } else { nil } }
        if literals.contains(where: { $0.contains("/") || $0.contains(":") }) {
            return L("Nazwa pliku nie może zawierać znaków / ani : („\(raw)”).")
        }
        if raw.hasSuffix(".") { return L("Nazwa pliku nie może kończyć się kropką („\(raw)”).") }
        return nil
    }
}
