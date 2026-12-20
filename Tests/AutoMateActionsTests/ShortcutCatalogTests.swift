import Foundation
import Testing
@testable import AutoMateActions

@Suite("ShortcutCatalog")
struct ShortcutCatalogTests {
    @Test("parse: nazwa i identyfikator w nawiasie na końcu linii")
    func parseListWithIdentifiers() {
        let output = "Jeśli (E662-…)\nTryb skupienia PRACA (BCB6-…)\n"
        #expect(ShortcutCatalog.parse(output) == [
            ShortcutInfo(name: "Jeśli", id: "E662-…"),
            ShortcutInfo(name: "Tryb skupienia PRACA", id: "BCB6-…"),
        ])
    }

    @Test("parse: identyfikatorem jest ostatnia para nawiasów")
    func parseNameWithParentheses() {
        let result = ShortcutCatalog.parse("A (b) (UUID-1)")
        #expect(result == [ShortcutInfo(name: "A (b)", id: "UUID-1")])
    }

    @Test("parse: puste linie są pomijane")
    func parseSkipsBlankLines() {
        let result = ShortcutCatalog.parse("\n  \nA (1)\n\n")
        #expect(result == [ShortcutInfo(name: "A", id: "1")])
    }

    @Test("parse: puste nawiasy na końcu to brak identyfikatora")
    func parseEmptyParentheses() {
        #expect(ShortcutCatalog.parse("Skrót ()") == [ShortcutInfo(name: "Skrót", id: nil)])
    }

    @Test("list: przekroczony limit czasu to błąd, a nie pusta lista")
    func listTimeoutThrows() async {
        let process = FakeProcessRunner()
        process.setResult(.success(.init(exitCode: 0, stdout: "A (1)\n", stderr: "", timedOut: true)))
        await #expect(throws: (any Error).self) { _ = try await ShortcutCatalog(process: process).list() }
    }

    @Test("list: uruchamia shortcuts list --show-identifiers; kod ≠ 0 rzuca błąd ze stderr")
    func listRunsShortcutsCLI() async throws {
        let process = FakeProcessRunner()
        process.setResult(.success(.init(exitCode: 0, stdout: "A (1)\n", stderr: "", timedOut: false)))
        let items = try await ShortcutCatalog(process: process).list()

        #expect(process.requests == [ProcessRequest(
            executable: "/usr/bin/shortcuts", arguments: ["list", "--show-identifiers"], timeout: .seconds(10))])
        #expect(items == [ShortcutInfo(name: "A", id: "1")])

        process.setResult(.success(.init(exitCode: 1, stdout: "", stderr: "awaria", timedOut: false)))
        do {
            _ = try await ShortcutCatalog(process: process).list()
            Issue.record("oczekiwano błędu")
        } catch {
            #expect("\(error)".contains("awaria"))
        }
    }
}
