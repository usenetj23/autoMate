import Foundation
import Testing
@testable import AutoMateCore

@Suite("StateKey")
struct StateKeyTests {
    @Test("klucz dokładny pokrywa tylko siebie")
    func exactKeyCoversOnlyItself() {
        let key: StateKey = "power.ac"
        #expect(key.covers("power.ac"))
        #expect(!key.covers("power.acx"))
        #expect(!key.covers("power"))
    }

    @Test("wzorzec z .* pokrywa klucze o tym prefiksie")
    func wildcardCoversPrefix() {
        let pattern: StateKey = "app.window.*"
        #expect(pattern.covers("app.window.title"))
        #expect(pattern.covers("app.window.focused"))
    }

    @Test("wzorzec z .* nie pokrywa podobnych prefiksów ani samego rodzica")
    func wildcardDoesNotOverMatch() {
        let pattern: StateKey = "app.window.*"
        #expect(!pattern.covers("app.windowing.title"))
        #expect(!pattern.covers("app.window"))
        #expect(!pattern.covers("app.frontmost"))
    }

    @Test("sourceStatus buduje przewidywalny klucz")
    func sourceStatusKey() {
        #expect(StateKey.sourceStatus("vpn") == "source.vpn.status")
    }

    @Test("Codable zapisuje klucz jako zwykły string")
    func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(StateKey("network.online"))
        #expect(String(decoding: data, as: UTF8.self) == "\"network.online\"")
        #expect(try JSONDecoder().decode(StateKey.self, from: data) == "network.online")
    }
}
