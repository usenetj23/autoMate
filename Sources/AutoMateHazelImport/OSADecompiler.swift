import Foundation
import OSAKit

/// Odzyskuje tekst ze skompilowanego AppleScriptu (`FasdUAS…`), którego Hazel trzyma w regule jako bajty.
public enum OSADecompiler {
    /// Skompilowany AppleScript zaczyna się od `FasdUAS`. Bez tej kontroli OSAKit uznałby dowolne bajty za tekst skryptu
    /// (sprawdzone: `[1, 2, 3]` daje „źródło”), więc śmieci mogłyby zostać zaimportowane jako skrypt do uruchomienia.
    static let signature = Data("FasdUAS".utf8)

    public static func source(of compiled: Data) -> String? {
        guard compiled.starts(with: signature), let script = try? OSAScript(compiledData: compiled, from: nil, using: []) else { return nil }
        let text = script.source
        return text.isEmpty ? nil : text
    }
}
