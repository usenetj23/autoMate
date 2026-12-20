import AutoMateCore
import AutoMateTriggers
import Foundation

// Polecenie Intermezzo w akcji wyzwalacza: wybór pozycji z katalogu i (dla poleceń z czasem) wpisany czas.
extension TriggerEditorModel {
    public var defaultIntermezzoCommand: String { "break/short" }

    public func intermezzoCommand(_ scope: ActionScope) -> String? { action(scope)?.intermezzo }

    /// Pozycja katalogu, do której pasuje zapisane polecenie.
    public func intermezzoEntry(_ scope: ActionScope) -> IntermezzoCommand.Entry? {
        guard let command = intermezzoCommand(scope) else { return nil }
        let parts = command.split(separator: "/", omittingEmptySubsequences: false)
        return IntermezzoCommand.entries.first { entry in
            let pattern = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            return pattern.count == parts.count && zip(pattern, parts).allSatisfy { $0 == "<czas>" || $0 == $1 }
        }
    }

    /// Czas zapisanego polecenia (ostatni człon), albo pusty tekst, gdy polecenie go nie ma.
    public func intermezzoTime(_ scope: ActionScope) -> String {
        guard intermezzoEntry(scope)?.takesTime == true, let command = intermezzoCommand(scope) else { return "" }
        return command.split(separator: "/").last.map(String.init) ?? ""
    }

    /// Wybór pozycji z listy; polecenie z czasem dostaje poprzedni czas albo `10m`.
    public func chooseIntermezzoEntry(_ path: String, scope: ActionScope) {
        guard let entry = IntermezzoCommand.entries.first(where: { $0.path == path }) else { return }
        let previous = intermezzoTime(scope)
        let command = entry.takesTime
            ? entry.path.replacingOccurrences(of: "<czas>", with: previous.isEmpty ? "10m" : previous)
            : entry.path
        setIntermezzo(command, scope: scope)
    }

    /// Wpisany czas trafia do polecenia także wtedy, gdy jest niepoprawny: walidacja pokaże wtedy błąd.
    public func setIntermezzoTime(_ text: String, scope: ActionScope) {
        guard let entry = intermezzoEntry(scope), entry.takesTime else { return }
        // Tylko znaki czasu: „/” w polu rozbiłby ścieżkę polecenia (`postpone/1/`), po czym wybór pozycji przestałby działać.
        let trimmed = String(text.filter { "0123456789smhd".contains($0) }.prefix(6))
        setIntermezzo(entry.path.replacingOccurrences(of: "<czas>", with: trimmed), scope: scope)
    }
}
