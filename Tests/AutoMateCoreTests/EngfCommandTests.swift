import AutoMateCore
import Testing

@Suite struct EngfCommandTests {
    @Test func everyEntryHasArguments() {
        #expect(EngfCommand.arguments(for: "lockdown/on") == ["lockdown", "on"])
        #expect(EngfCommand.arguments(for: "resume") == ["resume"])
        #expect(EngfCommand.arguments(for: "mode/deny") == ["mode", "set", "deny"])
        #expect(EngfCommand.arguments(for: "profile/Dom i praca") == ["profile", "use", "Dom i praca"])
        for entry in EngfCommand.entries where !entry.takesProfile { #expect(EngfCommand.normalize(entry.path) == entry.path) }
    }

    @Test func protectionCannotBeLoweredOrRulesChanged() {
        for bad in ["", "pause/1h", "mode/allow", "group/off", "block/x", "lockdown", "lockdown/on/x", "lockdown/on --json", "profile/",
                    "profile/  ", "profile/--json", "profile/a\nb", "profile/" + String(repeating: "a", count: 101)] {
            #expect(EngfCommand.normalize(bad) == nil, "\(bad)")
            #expect(EngfCommand.arguments(for: bad) == nil, "\(bad)")
        }
    }
}
