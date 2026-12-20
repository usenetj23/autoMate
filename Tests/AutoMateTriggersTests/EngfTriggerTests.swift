import AutoMateCore
import Foundation
import Testing
@testable import AutoMateTriggers

@Suite struct EngfTriggerTests {
    private func yaml(_ type: String, _ name: String, _ id: Int, _ event: String) -> String {
        """
          - id: 5F2C0000-0000-0000-0000-00000000000\(id)
            name: "\(name)"
            type: \(type)
            events: [\(event)]
            actions:
              default:
                notify: {title: "a", body: "b"}

        """
    }

    @Test func retiredHostSwitchTriggerIsSkippedAndTheRestLoads() throws {
        let file = "version: 1\ntriggers:\n" + yaml("hostSwitch", "Stary", 1, "activated") + yaml("engf", "Nowy", 2, "protectionOff")
        let triggers = try TriggerFile.parse(yaml: file)
        #expect(triggers.map(\.name) == ["Nowy"])
        #expect(triggers.first?.kind == .engf)
        #expect((try? TriggerFile.parse(yaml: "version: 1\ntriggers:\n" + yaml("inny", "X", 1, "activated"))) == nil)
    }

    @Test func commandRoundTripsAndIsValidated() throws {
        var t = Trigger(name: "T", kind: .engf, events: [.protectionOff], defaultAction: TriggerAction(engf: "lockdown/on"))
        t.eventActions[.protectionOff] = TriggerAction(engf: "profile/Dom \"1\"")
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
        #expect(TriggerValidation.problems(t, existingNames: []).isEmpty)
        t.eventActions = [:]
        for bad in ["profile/", "pause/1h"] {
            t.defaultAction = TriggerAction(engf: bad)
            #expect(!TriggerValidation.problems(t, existingNames: []).isEmpty, "\(bad)")
        }
    }
}
