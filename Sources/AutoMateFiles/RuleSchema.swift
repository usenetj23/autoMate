import AutoMateCore
import Foundation

/// Rodzaj wartości, jakiej wymaga operator (steruje edytorem w GUI i walidacją).
public enum ValueKind: Equatable, Sendable {
    case none
    case text
    /// Rozmiar w bajtach (edytor z jednostkami KB/MB/GB).
    case size
    case duration
    case date
    case colorLabel
    /// Nieujemna liczba całkowita (głębokość, liczba elementów, atrybut liczbowy Spotlight).
    case count
    /// Pora dnia w minutach od północy (0…1439).
    case timeOfDay
    /// Punkt na mapie i promień.
    case location
    /// Treść skryptu (język wynika z atrybutu).
    case script
}

public struct OperatorSpec: Equatable, Sendable {
    public let op: ConditionOperator
    public let value: ValueKind
}

/// Jedno źródło prawdy: który atrybut dopuszcza które operatory i jakiej wartości wymagają. Silnik (ewaluator) musi obsługiwać
/// każdy zadeklarowany tu operator (test spójności w `ConditionEvaluator`), a walidacja przed zapisem i edytor czytają tę samą tabelę.
public enum RuleSchema {
    private static let textOperators: [OperatorSpec] = [
        .init(op: .equals, value: .text), .init(op: .contains, value: .text), .init(op: .beginsWith, value: .text),
        .init(op: .endsWith, value: .text), .init(op: .matchesRegex, value: .text),
    ]

    private static let dateOperators: [OperatorSpec] = [
        .init(op: .inLast, value: .duration), .init(op: .isToday, value: .none),
        .init(op: .isBefore, value: .date), .init(op: .isAfter, value: .date),
    ]

    public static func operators(for attribute: FileAttribute) -> [OperatorSpec] {
        switch attribute {
        case .name, .fileName, .fileExtension, .contents:
            textOperators
        case .comment, .sourceURL:
            textOperators + [.init(op: .isEmpty, value: .none)]
        case .kind:
            [.init(op: .conformsTo, value: .text), .init(op: .equals, value: .text)]
        case .size:
            [.init(op: .equals, value: .size), .init(op: .greaterThan, value: .size), .init(op: .lessThan, value: .size)]
        case .dateAdded, .dateCreated, .dateModified, .dateLastOpened, .dateTaken:
            dateOperators + [.init(op: .isAfterLastMatched, value: .none)]
        case .contentField:
            [.init(op: .containsField, value: .text)]
        case .gpsPlace:
            textOperators
        case .gpsLocation:
            [.init(op: .withinRadius, value: .location), .init(op: .isEmpty, value: .none)]
        case .customField:
            textOperators + [.init(op: .isEmpty, value: .none)]
        case .dateLastMatched:
            dateOperators + [.init(op: .isEmpty, value: .none)]
        case .tags:
            [.init(op: .contains, value: .text), .init(op: .isEmpty, value: .none)]
        case .colorLabel:
            [.init(op: .equals, value: .colorLabel)]
        case .isLocked, .anyFile:
            [.init(op: .isTrue, value: .none)]
        case .currentTime:
            [.init(op: .isAfter, value: .timeOfDay), .init(op: .isBefore, value: .timeOfDay)]
        case .subfolderDepth, .subItemCount:
            [.init(op: .equals, value: .count), .init(op: .greaterThan, value: .count), .init(op: .lessThan, value: .count)]
        case .passesShell, .passesAppleScript, .passesJavaScript:
            [.init(op: .isTrue, value: .script)]
        case .other:
            textOperators + [.init(op: .greaterThan, value: .count), .init(op: .lessThan, value: .count), .init(op: .isEmpty, value: .none)]
        }
    }

    public static func valueKind(of attribute: FileAttribute, _ op: ConditionOperator) -> ValueKind? {
        operators(for: attribute).first { $0.op == op }?.value
    }

    /// Błąd warunku (operator niedozwolony dla atrybutu, zła wartość, niepoprawny regex) albo `nil`.
    public static func problem(for condition: Condition) -> String? {
        guard let kind = valueKind(of: condition.attribute, condition.op) else {
            return L("Operator „\(condition.op.rawValue)” nie jest dozwolony dla atrybutu „\(condition.attribute.rawValue)”.")
        }
        if condition.attribute == .contentField || condition.attribute == .customField {
            if !FieldValue.isValidName(condition.key ?? "") { return L("Nazwa pola: 1–40 liter, cyfr lub „_” (np. numer_konta).") }
        }
        if condition.attribute == .other {
            let key = condition.key ?? ""
            if key.isEmpty || key.count > 120 || key.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" || $0 == ":") }) {
                return L("Wybierz poprawny atrybut Spotlight (klucz np. kMDItemDurationSeconds).")
            }
        }
        switch (kind, condition.value) {
        case (.location, .location(let lat, let lon, let radius)):
            guard (-90...90).contains(lat), (-180...180).contains(lon) else { return L("Współrzędne poza zakresem (szerokość −90…90, długość −180…180).") }
            guard lat != 0 || lon != 0 else { return L("Ustaw punkt (środek 0, 0 oznacza „nieustawiony”).") }
            return (1...20_000_000).contains(radius) ? nil : L("Promień musi mieścić się w zakresie 1 m…20 000 km.")
        case (.count, .number(let number)):
            return number >= 0 ? nil : L("Liczba nie może być ujemna.")
        case (.timeOfDay, .number(let minutes)):
            return (0...1439).contains(minutes) ? nil : L("Pora dnia musi mieścić się w 00:00…23:59.")
        case (.script, .text(let script)):
            if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("Skrypt warunku jest pusty.") }
            return script.utf8.count <= ScriptAction.maxInlineBytes ? nil : L("Skrypt warunku jest za długi.")
        case (.none, .none):
            return nil
        case (.text, .text(let text)):
            if text.isEmpty { return L("Wartość warunku „\(condition.attribute.rawValue)” nie może być pusta.") }
            if condition.op == .matchesRegex, (try? NSRegularExpression(pattern: text)) == nil {
                return L("Niepoprawne wyrażenie regularne „\(text)”.")
            }
            return nil
        case (.size, .number(let bytes)):
            return bytes >= 0 ? nil : L("Rozmiar nie może być ujemny.")
        case (.colorLabel, .number(let number)):
            return ColorLabel(Int(clamping: number)).isValid && number >= 0 ? nil : L("Kolor etykiety musi mieścić się w zakresie 0…7.")
        case (.duration, .duration(let duration)):
            return duration.problem
        case (.date, .date):
            return nil
        default:
            return L("Wartość warunku „\(condition.attribute.rawValue)” ma zły rodzaj dla operatora „\(condition.op.rawValue)”.")
        }
    }

    /// Błędy całego drzewa (głębokość, wszystkie liście).
    public static func problems(in node: ConditionNode) -> [String] {
        var out: [String] = []
        if node.depth > ConditionNode.maxDepth { out.append(L("Warunki są zagnieżdżone zbyt głęboko (najwyżej \(ConditionNode.maxDepth) poziomów).")) }
        out += node.leaves.compactMap(problem(for:))
        return out
    }
}
