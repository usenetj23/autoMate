import AutoMateCore
import AutoMateFiles
import Foundation

/// Plik `file-rules.yaml` należący do GUI: odczyt z kontrolą uprawnień, zapis atomowy (0600) i kopia ostatniej dobrej wersji.
public struct FileRuleStore: Sendable {
    private let url: URL

    public init(url: URL) { self.url = url }

    /// `nil`, gdy pliku nie ma; błąd, gdy plik nie jest bezpieczny (obcy właściciel, zapis dla innych).
    public func loadText() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let problem = ConfigFileSafety.problem(atPath: url.path) {
            throw FileRuleFileError(path: url.path, message: problem)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Wczytuje i parsuje; brak pliku to pusty zestaw.
    public func load() throws -> FileRuleSet {
        guard let text = try loadText() else { return FileRuleSet() }
        return try FileRuleFile.parse(yaml: text)
    }

    /// Najpierw sprawdza, czy zestaw jest poprawny i czy parser wczyta zapisywaną treść: lepszy błąd zapisu niż zepsuty plik
    /// (`parse(encode(x))` musi dać ten sam zestaw). Przed nadpisaniem poprawnego pliku zostawia kopię w `file-rules.yaml.bak`
    /// (0600); zepsuty plik nie zastępuje kopii. Reguły zablokowane (nieznane tej wersji) wracają do pliku bez zmian.
    public func save(_ set: FileRuleSet) throws {
        if let problem = set.savingProblems.first {
            throw FileRuleFileError(path: "", message: L("zapis wstrzymany: \(problem)"))
        }
        let text = FileRuleFile.encode(set)
        do {
            guard try FileRuleFile.parse(yaml: text) == set else {
                throw FileRuleFileError(path: "", message: L("zapisana treść różni się od zestawu w pamięci"))
            }
        } catch {
            throw FileRuleFileError(path: "", message: L("zapis wstrzymany, program nie wczytałby tej treści: \(String(describing: error))"))
        }
        try backUpCurrentFile()
        try AtomicFileWriter.write(Data(text.utf8), to: url)
    }

    private func backUpCurrentFile() throws {
        guard let current = try? String(contentsOf: url, encoding: .utf8),
              (try? FileRuleFile.parse(yaml: current)) != nil else { return }
        let backup = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak")
        try AtomicFileWriter.write(Data(current.utf8), to: backup)
    }
}
