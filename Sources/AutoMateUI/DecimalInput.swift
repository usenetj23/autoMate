import AutoMateCore
import Foundation

/// Pole z liczbą rzeczywistą (współrzędne miejsca). Przecinek i kropka są równoważne, bo użytkownik z polskimi
/// ustawieniami wpisze „52,23”; niepoprawny tekst blokuje zapis, a nie zmienia się po cichu.
public enum DecimalField: CaseIterable, Hashable, Sendable {
    case placeLatitude, placeLongitude

    public var label: String {
        switch self {
        case .placeLatitude: L("Szerokość geograficzna")
        case .placeLongitude: L("Długość geograficzna")
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .placeLatitude: -90...90
        case .placeLongitude: -180...180
        }
    }
}

public enum DecimalInput: Equatable, Sendable {
    case empty
    case value(Double)
    case invalid(String)

    public var isInvalid: Bool {
        if case .invalid = self { return true }
        return false
    }

    public static func parse(_ text: String, field: DecimalField) -> DecimalInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        guard normalized.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-" || $0 == "+") }),
              let number = Double(normalized), number.isFinite
        else { return .invalid(L("Pole „\(field.label)” wymaga liczby, np. 52,2297.")) }
        guard field.range.contains(number) else {
            return .invalid(L("Pole „\(field.label)”: wartość poza zakresem (\(Int(field.range.lowerBound))…\(Int(field.range.upperBound)))."))
        }
        return .value(number)
    }

    /// Tekst do pola: najkrótszy zapis bez zbędnych zer, z kropką (zapis pliku i klucza pamięci jest ten sam).
    public static func text(_ value: Double) -> String {
        // Zwykły zapis dziesiętny (do 6 miejsc), nigdy wykładniczy: `parse` nie przyjmuje „1e-05”.
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" || text.isEmpty ? "0" : text
    }
}
