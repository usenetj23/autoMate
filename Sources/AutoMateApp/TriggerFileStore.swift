import AutoMateCore
import AutoMateTriggers
import Foundation

/// Plik `triggers.yaml` należący do GUI: odczyt z kontrolą uprawnień, zapis atomowy (0600).
public struct TriggerFileStore: Sendable {
    private let url: URL

    public init(url: URL) { self.url = url }

    /// `nil`, gdy pliku nie ma; błąd, gdy plik nie jest bezpieczny (obcy właściciel, zapis dla innych).
    public func loadText() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let problem = ConfigFileSafety.problem(atPath: url.path) {
            throw TriggerFileError(path: url.path, message: problem)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Najpierw sprawdza, czy demon wczyta nową treść: lepszy błąd zapisu niż zepsuty plik. Przed nadpisaniem
    /// poprawnego pliku zostawia jego kopię w `triggers.yaml.bak` (0600); zepsuty plik nie zastępuje kopii,
    /// bo ma w niej zostać ostatnia dobra wersja.
    public func save(_ triggers: [Trigger]) throws {
        let text = TriggerFile.encode(triggers)
        do {
            _ = try TriggerFile.parse(yaml: text)
        } catch {
            throw TriggerFileError(path: "", message: L("zapis wstrzymany, demon nie wczytałby tej treści: \(String(describing: error))"))
        }
        try backUpCurrentFile()
        try AtomicFileWriter.write(Data(text.utf8), to: url)
    }

    private func backUpCurrentFile() throws {
        guard let current = try? String(contentsOf: url, encoding: .utf8),
              (try? TriggerFile.parse(yaml: current)) != nil else { return }
        let backup = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak")
        try AtomicFileWriter.write(Data(current.utf8), to: backup)
    }
}
