import Foundation
import Testing
@testable import AutoMateApp

@Suite("DiagnosticLogFile")
struct DiagnosticLogFileTests {
    @Test("dopisuje linie do pliku 0600 i tworzy brakujący katalog")
    func appendsToFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Logs/autoMate.log")
        let log = DiagnosticLogFile(url: url)

        log.append("pierwsza")
        log.append("druga")

        #expect(try String(contentsOf: url, encoding: .utf8) == "pierwsza\ndruga\n")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("niedostępna ścieżka nie przerywa pracy")
    func unwritablePathIsIgnored() {
        DiagnosticLogFile(url: URL(fileURLWithPath: "/dev/null/brak/log")).append("x")
    }
}

@Suite("ChangedMessageFilter")
struct ChangedMessageFilterTests {
    @Test("ten sam błąd raz, nowa treść znów, poprawny odczyt kasuje pamięć")
    func logsOnlyOnChange() {
        let filter = ChangedMessageFilter()
        #expect(filter.shouldLog("zły YAML", for: "t"))
        #expect(!filter.shouldLog("zły YAML", for: "t"))
        #expect(filter.shouldLog("inny błąd", for: "t"))
        #expect(!filter.shouldLog(nil, for: "t"))
        #expect(filter.shouldLog("inny błąd", for: "t"))
    }

    @Test("pliki mają osobną pamięć")
    func keysAreIndependent() {
        let filter = ChangedMessageFilter()
        #expect(filter.shouldLog("błąd", for: "config"))
        #expect(filter.shouldLog("błąd", for: "triggers"))
    }
}
