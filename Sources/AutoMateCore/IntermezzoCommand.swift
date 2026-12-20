import Foundation

/// Polecenie dla aplikacji Intermezzo (przypomnienia o przerwach, `com.automit.Intermezzo`), wysyłane jej adresem
/// `intermezzo://<ścieżka>`. Dopuszczone są tylko polecenia ze stałej listy (bez `debug`, `settings`, `button` i `state`: trzy pierwsze otwierają dowolne okna lub akcje po tytule, `state` zwraca dane pod cudzy adres):
/// ścieżka trafia do `open`, a plik wyzwalaczy nie powinien móc otworzyć niczego innego.
public enum IntermezzoCommand {
    public static let bundleIdentifier = "com.automit.Intermezzo"

    public struct Entry: Sendable, Equatable {
        /// Ścieżka po `intermezzo://`; `<czas>` to liczba z opcjonalnym `s|m|h|d` (np. `10m`).
        public let path: String
        public let title: String
        /// Czy ścieżka wymaga czasu na końcu.
        public var takesTime: Bool { path.hasSuffix("<czas>") }
    }

    public static let entries: [Entry] = [
        Entry(path: "break/short", title: L("Krótka przerwa teraz")),
        Entry(path: "break/long", title: L("Długa przerwa teraz")),
        Entry(path: "skip", title: L("Pomiń przerwę")),
        Entry(path: "postpone/<czas>", title: L("Odrocz najbliższą przerwę")),
        Entry(path: "pause", title: L("Wstrzymaj timer przerw")),
        Entry(path: "resume", title: L("Wznów timer przerw")),
        Entry(path: "reset", title: L("Zeruj cykl przerw")),
        Entry(path: "stop-sound", title: L("Zatrzymaj dźwięk przerwy")),
        Entry(path: "flash", title: L("Błysk ekranu")),
        Entry(path: "notify", title: L("Powiadomienie testowe")),
        Entry(path: "panel", title: L("Otwórz panel")),
        Entry(path: "panel-close", title: L("Zamknij panel")),
        Entry(path: "light/on", title: L("Włącz barwę ekranu wg pory dnia")),
        Entry(path: "light/off", title: L("Wyłącz barwę ekranu")),
        Entry(path: "light/pause/<czas>", title: L("Wstrzymaj barwę ekranu")),
        Entry(path: "awake/on", title: L("Włącz czuwanie")),
        Entry(path: "awake/off", title: L("Wyłącz czuwanie")),
        Entry(path: "awake/toggle", title: L("Przełącz czuwanie")),
        Entry(path: "awake/for/<czas>", title: L("Czuwanie na czas")),
    ]

    /// Czas jak w Intermezzo: liczba całkowita z opcjonalnym `s|m|h|d`, do 9999.
    static func isTime(_ text: Substring) -> Bool {
        guard !text.isEmpty else { return false }
        let digits = text.last?.isLetter == true ? text.dropLast() : text
        if text.last?.isLetter == true, !["s", "m", "h", "d"].contains(text.last!) { return false }
        return !digits.isEmpty && digits.count <= 4 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Poprawna ścieżka polecenia (bez `intermezzo://`) albo `nil`.
    public static func normalize(_ raw: String) -> String? {
        let path = raw.trimmingCharacters(in: .whitespaces)
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for entry in entries {
            let pattern = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard pattern.count == parts.count else { continue }
            var matches = true
            for (want, got) in zip(pattern, parts) {
                if want == "<czas>" ? !isTime(got) : want != got { matches = false; break }
            }
            if matches { return path }
        }
        return nil
    }

    /// Adres do `open`; `nil` dla niepoprawnej ścieżki.
    public static func url(for path: String) -> String? {
        normalize(path).map { "intermezzo://\($0)" }
    }
}
