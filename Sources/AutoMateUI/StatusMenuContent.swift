import AutoMateCore
import Foundation

/// Tekst menu w pasku: liczba aktywnych wyzwalaczy, błędy plików i tytuł przycisku wstrzymania.
struct StatusMenuContent: Equatable {
    var activeLine: String
    var errorLines: [String]
    var pauseTitle: String

    static func make(activeCount: Int, errors: [String], paused: Bool) -> StatusMenuContent {
        StatusMenuContent(
            activeLine: L("Aktywne wyzwalacze: \(activeCount)"),
            errorLines: errors.map { L("Błąd: \(shortened($0))") },
            pauseTitle: paused ? L("Wznów") : L("Wstrzymaj"))
    }

    /// Komunikaty parsera bywają wielowierszowe; pełna treść jest w oknie.
    static func shortened(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }
}
