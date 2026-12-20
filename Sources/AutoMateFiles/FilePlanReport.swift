import AutoMateCore
import Foundation

/// Raport tekstowy z przebiegu reguł plikowych: po jednej linii na akcję i jedno zdanie podsumowania.
public enum FilePlanReport {
    /// Jedna linia na akcję z dopasowanej reguły: `<ścieżka> | <nazwa reguły> | <opis akcji> | <status>`.
    /// Akcje, do których reguła nie doszła (`notReached`), nie dostają linii.
    public static func lines(for results: [RuleRunResult], in folder: WatchedFolder) -> [String] {
        rows(for: results, in: folder).map { "\($0.path) | \($0.rule) | \($0.action) | \($0.status)" }
    }

    /// Te same dane w postaci strukturalnej (dla tabeli w GUI).
    public static func rows(for results: [RuleRunResult], in folder: WatchedFolder) -> [Row] {
        buildRows(for: results, in: folder)
    }

    /// `"<folder>: <N> plików, pasuje <M>, akcji <A>, błędów <F>"` — `A` nie liczy akcji „bez zmian”.
    public static func summary(for results: [RuleRunResult], in folder: WatchedFolder) -> String {
        let rowCount = buildRows(for: results, in: folder).filter { $0.status != noChangeText }.count
        let results = results.flatMap(\.flattened)
        let matchedCount = results.filter { !$0.matched.isEmpty }.count
        let failedCount = results.flatMap { $0.matched }.flatMap { $0.outcomes }.filter { $0.status == .failed }.count
        return L("\(folder.path): \(results.count) plików, pasuje \(matchedCount), akcji \(rowCount), błędów \(failedCount)")
    }

    // MARK: - Wiersze

    public struct Row: Equatable, Sendable, Identifiable {
        public var path: String
        public var rule: String
        public var action: String
        public var status: String
        public var id: String { "\(path)|\(rule)|\(action)|\(status)" }
        /// Nie jest „bez zmian” ani błędem ani pominięciem: coś się wykona (albo wykonało).
        public var isChange: Bool { status == L("podgląd") || status == L("wykonano") }
        public var isProblem: Bool { status.hasPrefix(L("błąd")) }
    }

    private static let noChangeText = L("bez zmian")

    private static func buildRows(for results: [RuleRunResult], in folder: WatchedFolder) -> [Row] {
        let results = results.flatMap(\.flattened)
        var out: [Row] = []
        for result in results {
            for matched in result.matched {
                for outcome in matched.outcomes {
                    guard let text = statusText(for: outcome) else { continue }
                    out.append(Row(path: displayPath(result.originalPath, in: folder), rule: matched.ruleName,
                                   action: describe(outcome.planned), status: text))
                }
            }
        }
        return out
    }

    // MARK: - Ścieżka

    /// Ścieżka względem foldera (bez wiodącego `/`); plik poza folderem zostaje z pełną ścieżką.
    /// `folder + "/"` jako przedrostek wyklucza pomyłkę `/d/in2/x` z `/d/in`.
    private static func displayPath(_ path: String, in folder: WatchedFolder) -> String {
        var base = folder.path
        while base.hasSuffix("/") && base.count > 1 { base = String(base.dropLast()) }
        let prefix = base + "/"
        guard path.hasPrefix(prefix), path.count > prefix.count else { return path }
        return String(path.dropFirst(prefix.count))
    }

    // MARK: - Opis akcji

    private static func describe(_ system: SystemAction, _ planned: PlannedAction) -> String {
        switch system {
        case .addComment: return L("dodaj komentarz")
        case .setExtensionHidden(let hidden): return hidden ? L("ukryj rozszerzenie") : L("pokaż rozszerzenie")
        case .setLocked(let locked): return locked ? L("zablokuj plik") : L("odblokuj plik")
        case .archive: return planned.destination.map { "spakuj → \($0)" } ?? L("spakuj")
        case .showInFinder: return L("pokaż w Finderze")
        case .makeAlias: return planned.destination.map { L("utwórz alias → \($0)") } ?? L("utwórz alias")
        case .importToMusic: return L("importuj do Muzyki")
        case .importToTV: return L("importuj do TV")
        case .runAutomator: return L("workflow Automatora")
        case .pause(let seconds): return "pauza \(seconds) s"
        case .notify: return L("powiadomienie")
        case .ignore: return L("ignoruj plik")
        case .syncTo: return planned.destination.map { "synchronizuj → \($0)" } ?? L("synchronizuj")
        case .upload(let url): return L("wyślij na \(url)")
        case .runRulesOnContents: return L("reguły na zawartości folderu")
        }
    }

    private static func describe(_ planned: PlannedAction) -> String {
        func withTarget(_ verb: String) -> String {
            guard let destination = planned.destination else { return verb }
            return "\(verb) → \(destination)"
        }
        if planned.discardsSource { return L("do Kosza (") + (planned.note ?? L("odrzucony")) + ")" }
        switch planned.action {
        case .move: return withTarget(L("przenieś"))
        case .copy: return withTarget(L("kopiuj"))
        case .rename: return withTarget(L("zmień nazwę"))
        case .trash: return L("do Kosza")
        case .deleteFromTrash: return L("usuń trwale z Kosza")
        case .system(let system): return Self.describe(system, planned)
        case .setColorLabel(let label): return "etykieta \(label.number)"
        case .addTags(let tags): return L("dodaj tagi: \(tags.joined(separator: ", "))")
        case .removeTags(let tags): return L("usuń tagi: \(tags.joined(separator: ", "))")
        case .unarchive: return withTarget(L("rozpakuj"))
        case .open: return L("otwórz")
        case .runShortcut(let name): return L("Skrót „\(name)”")
        case .sortIntoSubfolder: return withTarget(L("sortuj do podfolderu"))
        case .importToPhotos(let album): return album.map { L("importuj do Zdjęć (album „\($0)”)") } ?? L("importuj do Zdjęć")
        case .runScript(let script):
            return script.language == .shell ? L("skrypt powłoki") : script.language == .appleScript ? "AppleScript" : "JavaScript (JXA)"
        }
    }

    // MARK: - Status

    /// `nil` tylko dla `notReached` — taka akcja nie dostaje linii.
    private static func statusText(for outcome: ActionOutcome) -> String? {
        switch outcome.status {
        case .previewed: return L("podgląd")
        case .applied: return L("wykonano")
        case .failed:
            guard let message = outcome.message else { return L("błąd") }
            return L("błąd: \(message)")
        case .skipped: return L("pominięto: \(outcome.message ?? reason(of: outcome.planned.status) ?? "")")
        case .undone: return L("cofnięto")
        case nil:
            switch outcome.planned.status {
            case .notReached: return nil
            default: return noChangeText
            }
        }
    }

    private static func reason(of status: PlanStatus) -> String? {
        switch status {
        case .skipped(let why), .blocked(let why), .noChange(let why): return why
        case .willRun, .notReached: return nil
        }
    }
}
