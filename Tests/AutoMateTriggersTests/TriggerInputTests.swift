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
        #expect(!TriggerKind.clipboard(ClipboardSpec(includeText: true)).recordsDetail)
        #expect(TriggerKind.clipboard(ClipboardSpec()).recordsDetail)
        #expect(TriggerKind.window(app: nil, title: TextPattern(mode: .contains, value: "x")).recordsDetail)
        #expect(TriggerKind.vpn(services: []).recordsDetail)
    }
}

@Suite struct MessageSenderTests {
    @Test func numbersMatchAcrossFormattingButNotAcrossCountries() {
        #expect(MessageSpec.sameSender("+48 600 100 200", "+48600100200"))
        #expect(MessageSpec.sameSender("600-100-200", "+48600100200"))                         // bez kierunkowego: końcówka
        #expect(!MessageSpec.sameSender("+48 600 100 200", "+44600100200"))                    // inny kraj, ta sama końcówka
        #expect(!MessageSpec.sameSender("600100200", "+48٦٠٠١٠٠٢٠٠"))                           // cyfry arabskie to nie numer
        #expect(MessageSpec.sameSender("Jan@Example.com", "jan@example.com"))
    }
}
