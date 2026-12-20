import AutoMateCore
import AutoMateFiles
import AutoMateHazelImport
import Foundation
import Observation

/// Jeden folder Hazela gotowy do przejęcia: ścieżka, przetłumaczone reguły i liczba tych wymagających poprawki.
public struct HazelLibraryFolder: Equatable, Sendable, Identifiable {
    public var id: String { fileName }
    public var fileName: String
    public var folderPath: String?
    public var rules: [FileRule]
    public var needsAttention: Int
    public var error: String?
    /// Wskazówka z Hazela (nazwa pliku reguł, np. „Downloads”) i uwagi o opcjach folderu bez odpowiednika.
    public var hint: String? = nil
    public var notes: [String] = []
    public var enabledCount: Int { rules.filter(\.enabled).count }
    public var isReady: Bool { folderPath != nil && error == nil }
}

/// Import całej biblioteki Hazela (`~/Library/Application Support/Hazel/*.hazelrules`) jednym krokiem. Pliki nazywają się po folderze
/// (`<st_dev>-<i-węzeł>`), więc foldery da się odnaleźć sami; nieodnalezione trafiają na listę „do ręcznego przypisania” (import z
/// poziomu folderu nadal działa). Wszystko wchodzi **wyłączone**, a nowe foldery w trybie podglądu.
@MainActor @Observable
public final class HazelLibraryImportModel: Identifiable {
    public enum Phase: Equatable { case idle, scanning, ready, importing, done([String]) }

    public private(set) var phase: Phase = .idle
    public private(set) var items: [HazelLibraryFolder] = []

    public typealias Scanner = @Sendable () -> [HazelLibraryFolder]
    private let scanner: Scanner

    public init(scanner: @escaping Scanner = HazelLibraryImportModel.liveScan) { self.scanner = scanner }

    /// Pliki wyłączone z importu przez użytkownika (po nazwie pliku).
    public private(set) var skipped: Set<String> = []

    public var ready: [HazelLibraryFolder] { items.filter { $0.isReady && !skipped.contains($0.fileName) } }
    public var candidates: [HazelLibraryFolder] { items.filter(\.isReady) }
    public var unresolved: [HazelLibraryFolder] { items.filter { $0.folderPath == nil && $0.error == nil } }
    public var broken: [HazelLibraryFolder] { items.filter { $0.error != nil } }

    public func scan() async {
        phase = .scanning
        let scanner = self.scanner
        items = await Task.detached(priority: .utility) { scanner() }.value
        phase = .ready
    }

    /// Dopisuje wszystko, co ma folder, do zestawu reguł. Wynik: linie raportu.
    public func commit(into model: FileRulesModel) async {
        phase = .importing
        let result = await model.importHazelLibrary(ready.map { ($0.folderPath ?? "", $0.rules) })
        var lines = [L("Folderów: \(result.folders) (nowych \(result.newFolders)), dopisanych reguł: \(result.rules). Stan „włączona” jak w Hazelu, a nowe foldery są w trybie podglądu: reguły zaczną działać na plikach dopiero po świadomym wyjściu z podglądu.")]
        lines += ready.flatMap(\.notes)
        let attention = ready.map(\.needsAttention).reduce(0, +)
        if attention > 0 { lines.append(L("\(attention) reguł wymaga poprawki (zablokowane warunkiem „nigdy”).")) }
        if !unresolved.isEmpty { lines.append(L("Bez folderu zostało \(unresolved.count) plików: nie zaimportowano ich (przypisz folder i powtórz import).")) }
        phase = .done(lines)
    }

    /// Ręczne przypisanie (albo zmiana) folderu dla pliku reguł, którego folderu nie dało się odnaleźć.
    public func assignFolder(_ path: String, to fileName: String) {
        guard let index = items.firstIndex(where: { $0.fileName == fileName }), items[index].error == nil else { return }
        items[index].folderPath = path
        skipped.remove(fileName)
    }

    public func setIncluded(_ included: Bool, fileName: String) {
        if included { skipped.remove(fileName) } else { skipped.insert(fileName) }
    }

    public func reset() { phase = .idle; items = [] }

    // MARK: - Produkcja

    public static let liveScan: Scanner = {
        HazelLibrary.scan().map { entry in
            guard let data = try? Data(contentsOf: entry.file), data.count <= HazelRules.maxFileBytes else {
                return HazelLibraryFolder(fileName: entry.file.lastPathComponent, folderPath: entry.folderPath, rules: [], needsAttention: 0,
                                          error: L("nie można odczytać pliku"))
            }
            do {
                var result = try HazelRules.parse(data)
                var hint: String?
                var notes: [String] = []
                // pełne ustawienia z `.hazellocalrulesdb`: stan „włączona” każdej reguły, nazwa pliku reguł, opcje folderu
                if let local = HazelLocalSettings.companion(of: entry.file), let localData = try? Data(contentsOf: local), let settings = try? HazelLocalSettings.parse(localData) {
                    result = result.applying(active: settings.active)
                    hint = settings.rulesFileName
                    if settings.purgeDuplicates == true { notes.append(L("Hazel odrzucał duplikaty w tym folderze: użyj opcji „Wyrzuć nowy plik, jeśli duplikat” w akcji przenoszenia.")) }
                    if settings.purgePartialDownloads == true { notes.append(L("Hazel usuwał niepełne pobrania: autoMate je tylko pomija.")) }
                }
                return HazelLibraryFolder(fileName: entry.file.lastPathComponent, folderPath: entry.folderPath, rules: result.rules,
                                          needsAttention: result.needsAttention, error: nil, hint: hint, notes: notes)
            } catch {
                return HazelLibraryFolder(fileName: entry.file.lastPathComponent, folderPath: entry.folderPath, rules: [], needsAttention: 0,
                                          error: L("to nie jest eksport reguł Hazela"))
            }
        }
    }
}
