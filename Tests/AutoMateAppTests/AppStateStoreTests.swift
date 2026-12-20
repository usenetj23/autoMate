import AutoMateTriggers
import Foundation
import Testing
@testable import AutoMateApp

@Suite("AppStateStore")
struct AppStateStoreTests {
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test("zapis i odczyt zachowują stan")
    func stateRoundTrip() throws {
        try withDirectory { dir in
            let store = AppStateStore(url: dir.appendingPathComponent("state.json"))
            let id = UUID()
            let run = TriggerRun(
                triggerID: id, event: .connected, detail: "VPN", at: Date(timeIntervalSince1970: 1_000),
                outcome: .failed("błąd"))
            let state = AppState(paused: true, verbose: true, lastRuns: [id: run])
            try store.save(state)
            #expect(store.load() == state)
        }
    }

    @Test("brakujący i uszkodzony plik dają stan domyślny")
    func corruptStateGivesDefault() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("state.json")
            let store = AppStateStore(url: url)
            #expect(store.load() == AppState())
            try Data("{ nie json".utf8).write(to: url)
            #expect(store.load() == AppState())
        }
    }

    @Test("zły wpis lastRuns nie zeruje paused, verbose ani pozostałych wpisów")
    func badRunDoesNotResetState() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("state.json")
            let store = AppStateStore(url: url)
            let id = UUID()
            let run = TriggerRun(
                triggerID: id, event: .connected, detail: nil, at: Date(timeIntervalSince1970: 1_000), outcome: .ok)
            try store.save(AppState(paused: true, verbose: true, lastRuns: [id: run]))
            let text = try String(contentsOf: url, encoding: .utf8)
            // Dokładamy na początek listy (para klucz, wartość) wpisy z nieznanym zdarzeniem i złym kluczem.
            let broken = text.replacingOccurrences(
                of: "\"lastRuns\" : [",
                with: "\"lastRuns\" : [ \"\(UUID().uuidString)\", { \"event\": \"nieznane\" }, \"zły klucz\", { },")
            #expect(broken != text)
            try Data(broken.utf8).write(to: url)

            #expect(store.load() == AppState(paused: true, verbose: true, lastRuns: [id: run]))
        }
    }

    @Test("lastRuns niebędące listą oraz zły typ pola dają wartości domyślne tylko dla tego pola")
    func badFieldsFallBackOneByOne() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("state.json")
            try Data(#"{"paused": true, "verbose": "tak", "lastRuns": 7}"#.utf8).write(to: url)
            #expect(AppStateStore(url: url).load() == AppState(paused: true, verbose: false, lastRuns: [:]))
        }
    }

    @Test("plik stanu ma tryb 0600")
    func savePermissions0600() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("state.json")
            try AppStateStore(url: url).save(AppState())
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }
}
