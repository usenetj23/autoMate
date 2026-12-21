import Testing
@testable import AutoMateRules

@Suite struct YAMLLimitsTests {
    @Test func aNestedAliasBombIsRejectedQuicklyAndNormalYAMLPasses() {
        var lines = ["a0: &a0 [x, x, x, x, x, x, x, x, x, x]"]
        for level in 1...9 {
            let refs = Array(repeating: "*a\(level - 1)", count: 10).joined(separator: ", ")
            lines.append("a\(level): &a\(level) [\(refs)]")
        }
        let bomb = lines.joined(separator: "\n")
        #expect(bomb.utf8.count < 1_000)
        #expect(!YAMLLimits.isWithinLimits(bomb))
        #expect(YAMLLimits.isWithinLimits("rules:\n  - { name: r, when: { key: vpn.connected, is: true } }\n"))
        #expect(YAMLLimits.isWithinLimits("base: &b { x: 1 }\nuse: *b\n"))                // zwykły alias jest dozwolony
    }
}
