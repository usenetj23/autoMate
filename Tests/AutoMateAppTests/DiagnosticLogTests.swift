import Foundation
import Testing
import AutoMateCore
@testable import AutoMateApp

@Suite struct DiagnosticLogTests {
    @Test func anOversizedLogKeepsOnlyItsTailFromAWholeLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = (0..<400).map { "wiersz \($0) " + String(repeating: "x", count: 40) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        DiagnosticLogFile.trimIfNeeded(url, maxBytes: 4_000, keptBytes: 1_000)
        let kept = try String(contentsOf: url, encoding: .utf8)
        #expect(kept.utf8.count <= 1_000 && kept.hasPrefix("wiersz ") && kept.hasSuffix("wiersz 399 " + String(repeating: "x", count: 40) + "\n"))
        DiagnosticLogFile.trimIfNeeded(url, maxBytes: 4_000, keptBytes: 1_000)                 // mały plik zostaje bez zmian
        #expect(try String(contentsOf: url, encoding: .utf8) == kept)
    }

    @Test func privateStateValuesAreHidden() {
        #expect(StateChangeLogger.isPrivate("window.title") && StateChangeLogger.isPrivate("calendar.next.title"))
        #expect(StateChangeLogger.isPrivate("reminders.t-1.due"))
        #expect(StateChangeLogger.isPrivate("clipboard.last") && !StateChangeLogger.isPrivate("clipboard.count"))
        #expect(!StateChangeLogger.isPrivate("vpn.connected"))
    }
}
