import Foundation
import Testing
@testable import AutoMateApp

/// Plik konfiguracji może zawierać AppleScript, więc jest kodem wykonywanym z uprawnieniami aplikacji.
@Suite("ConfigFileSafety")
struct ConfigFileSafetyTests {
    /// Tworzy plik o danym trybie, wykonuje `body` i zawsze sprząta katalog tymczasowy.
    private func withFile(mode: Int, _ body: (String) -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.yaml").path
        FileManager.default.createFile(atPath: path, contents: Data("rules: []".utf8))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        body(path)
    }

    @Test("plik użytkownika bez zapisu dla grupy i innych jest bezpieczny")
    func ownFileIsSafe() throws {
        for mode in [0o600, 0o644] {
            try withFile(mode: mode) { #expect(ConfigFileSafety.problem(atPath: $0) == nil, "tryb \(String(mode, radix: 8))") }
        }
    }

    @Test("plik zapisywalny przez grupę lub innych jest odrzucany")
    func writableByOthersIsRejected() throws {
        for mode in [0o664, 0o666, 0o620] {
            try withFile(mode: mode) { #expect(ConfigFileSafety.problem(atPath: $0) != nil, "tryb \(String(mode, radix: 8))") }
        }
    }

    @Test("brak pliku nie jest problemem bezpieczeństwa (zgłosi go wczytanie)")
    func missingFile() {
        #expect(ConfigFileSafety.problem(atPath: "/nie/ma/takiego/pliku.yaml") == nil)
    }
}
