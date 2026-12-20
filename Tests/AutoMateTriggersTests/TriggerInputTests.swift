import Testing
@testable import AutoMateTriggers

@Suite struct TriggerInputTests {
    @Test func withoutDetail() {
        #expect(TriggerInput.text(event: .connected, detail: nil, includeDetail: true) == "connected")
    }

    @Test func withDetail() {
        #expect(TriggerInput.text(event: .connected, detail: "WARSZTAT", includeDetail: true) == "connected\nWARSZTAT")
    }

    @Test func detailExcluded() {
        #expect(TriggerInput.text(event: .connected, detail: "WARSZTAT", includeDetail: false) == "connected")
    }

    @Test func renderTokens() {
        #expect(TriggerInput.render("{trigger}: {detail} {event}", event: .connected, detail: "WARSZTAT",
                                    trigger: "VPN praca") == "VPN praca: WARSZTAT connected")
        #expect(TriggerInput.render("[{detail}]", event: .ended, detail: nil, trigger: "t") == "[]")
    }

    @Test func renderDoesNotExpandTokensInsideValues() {
        // Detal pochodzi ze stanu systemu: token w jego treści nie jest rozwijany drugi raz.
        #expect(TriggerInput.render("{detail}/{event}", event: .matched, detail: "{trigger}", trigger: "X")
            == "{trigger}/matched")
    }

    @Test func itemTokenCarriesTheElementAndIsOptional() {
        #expect(TriggerInput.render("Od {item}: {detail}", event: .received, detail: "cześć", trigger: "t", item: "+48500100200") == "Od +48500100200: cześć")
        #expect(TriggerInput.render("[{item}]", event: .received, detail: nil, trigger: "t") == "[]")
        #expect(TriggerInput.render("{item}", event: .received, detail: nil, trigger: "t", item: "{detail}") == "{detail}")
    }

    @Test func messageDetailIsNeverPersistedInTheRunLog() {
        #expect(!TriggerKind.messageReceived(MessageSpec(anySender: true)).recordsDetail)
        #expect(TriggerKind.window(app: nil, title: TextPattern(mode: .contains, value: "x")).recordsDetail)
        #expect(TriggerKind.vpn(services: []).recordsDetail)
    }
}
