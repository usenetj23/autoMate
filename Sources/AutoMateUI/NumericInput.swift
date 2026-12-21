import AutoMateCore
import AutoMateSources
import Foundation

/// Pole liczbowe formularza.
public enum NumericField: CaseIterable, Hashable, Sendable {
    case cooldown, startOffset, endOffset, appDelay, batteryThreshold, timeEvery, timeMinute, sunOffset, audioMinPlaying, idleMinutes, displayMinimum, resourceThreshold, placeRadius, bleAbsent

    public var label: String {
        switch self {
        case .cooldown: L("Minimalny odstęp między uruchomieniami (s)")
        case .startOffset: L("Przesunięcie startu (min)")
        case .endOffset: L("Przesunięcie końca (min)")
        case .appDelay: L("Opóźnienie (s)")
        case .batteryThreshold: L("Próg baterii (%)")
        case .timeEvery: L("Powtarzaj co")
        case .timeMinute: L("W której minucie godziny")
        case .sunOffset: L("Przesunięcie względem słońca (min)")
        case .audioMinPlaying: L("Minimalny czas odtwarzania (s)")
        case .idleMinutes: L("Bezczynność (minuty)")
        case .displayMinimum: L("Co najmniej monitorów")
        case .resourceThreshold: L("Próg (% albo GB)")
        case .placeRadius: L("Promień (m)")
        case .bleAbsent: L("Uznaj za oddalone po ciszy (s)")
        }
    }

    public var allowsNegative: Bool { self == .startOffset || self == .endOffset || self == .sunOffset }

    /// Najmniejsza wartość, gdy walidacja wyzwalacza mówi o niej w innej jednostce niż pole (sekundy przy polu w minutach)
    /// albo gdy inaczej błąd pojawiłby się dopiero przy zapisie.
    var minimum: Int? {
        switch self {
        case .idleMinutes: return 1
        case .bleAbsent: return BLENearbyMatch.absentLimits.lowerBound
        case .placeRadius: return PlaceRegion.radiusLimits.lowerBound
        default: return nil
        }
    }

    /// Limit jak w parserze plików (30 dni), który chroni też przed przepełnieniem `Duration`.
    /// Próg baterii ma tu tylko zakres techniczny, a 1…99 sprawdza `TriggerValidation`.
    var maxMagnitude: Int {
        let seconds = Int(ConfigDuration.maxSeconds)
        switch self {
        case .cooldown, .appDelay: return seconds
        case .startOffset, .endOffset: return seconds / 60
        case .batteryThreshold: return 1_000
        case .timeEvery: return 1_440
        case .timeMinute: return 59
        case .sunOffset: return 720
        case .audioMinPlaying: return 3_600
        case .idleMinutes: return 1_440
        case .displayMinimum: return 16
        case .resourceThreshold: return 100_000
        case .placeRadius: return 100_000
        case .bleAbsent: return 3_600
        }
    }
}

/// Tekst pola liczbowego → wartość. Czysta funkcja, wołana przy każdym naciśnięciu klawisza,
/// bo `TextField(value:format:)` aktualizuje model dopiero po zatwierdzeniu.
public enum NumericInput: Equatable, Sendable {
    case empty
    case value(Int)
    case invalid(String)

    public var isInvalid: Bool {
        if case .invalid = self { return true }
        return false
    }

    /// Tylko liczby całkowite; przecinek i kropka to błąd, a nie cicha zmiana wartości.
    public static func parse(_ text: String, field: NumericField) -> NumericInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        let normalized = trimmed.replacingOccurrences(of: "−", with: "-")
        let looksNumeric = normalized.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "-" || $0 == "+") }
        // Liczba zbyt długa dla `Int` też tu trafia: format jest dobry, tylko wartość poza zakresem.
        let isTooLong = looksNumeric && normalized.contains(where: \.isNumber) && Int(normalized) == nil
            && normalized.dropFirst().allSatisfy(\.isNumber)
        guard let number = Int(normalized) else {
            return .invalid(isTooLong
                ? L("Pole „\(field.label)”: wartość poza zakresem.")
                : L("Pole „\(field.label)” wymaga liczby całkowitej."))
        }
        if number < 0, !field.allowsNegative {
            return .invalid(L("Pole „\(field.label)” nie może być ujemne."))
        }
        if let minimum = field.minimum, number < minimum {
            return .invalid(L("Pole „\(field.label)”: wartość poza zakresem (najmniejsza to \(minimum))."))
        }
        if abs(number) > field.maxMagnitude {
            return .invalid(L("Pole „\(field.label)”: wartość poza zakresem (największa to \(field.maxMagnitude))."))
        }
        return .value(number)
    }
}
