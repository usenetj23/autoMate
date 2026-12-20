import Foundation
import Testing
@testable import AutoMateFiles

@Suite struct NewConditionsTests {
    private let evaluator = ConditionEvaluator()
    private struct Meta: MetadataReading {
        var values: [String: MetadataValue]
        func value(at path: String, key: String) -> MetadataValue? { values[key] }
    }
    private final class Scripts: ConditionScriptRunning, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls = 0
        let result: Bool?
        init(_ result: Bool?) { self.result = result }
        func passes(language: ScriptLanguage, script: String, path: String, rule: String) -> Bool? { lock.withLock { calls += 1 }; return result }
    }
    private func matches(_ c: Condition, _ snapshot: FileSnapshot = FileSnapshot(path: "/x/a.txt"), _ context: EvaluationContext = EvaluationContext()) -> Bool {
        evaluator.matches(.leaf(c), for: snapshot, context: context)
    }

    @Test func anyFileAlwaysMatches() {
        #expect(matches(Condition(.anyFile, .isTrue)))
    }

    @Test func currentTimeComparesTheTimeOfDayInTheContextCalendar() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        let at1030 = cal.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 10, minute: 30))!
        let ctx = EvaluationContext(now: at1030, calendar: cal)
        #expect(matches(Condition(.currentTime, .isAfter, .number(9 * 60)), FileSnapshot(path: "/x"), ctx))
        #expect(!matches(Condition(.currentTime, .isAfter, .number(10 * 60 + 30)), FileSnapshot(path: "/x"), ctx))      // ściśle po
        #expect(matches(Condition(.currentTime, .isBefore, .number(11 * 60)), FileSnapshot(path: "/x"), ctx))
    }

    @Test func depthAndItemCountAreUnknownWhenNotSetAndNeverMatchEvenNegated() {
        var s = FileSnapshot(path: "/x/a/b.txt"); s.subfolderDepth = 2; s.itemCount = 5
        #expect(matches(Condition(.subfolderDepth, .equals, .number(2)), s) && matches(Condition(.subfolderDepth, .greaterThan, .number(1)), s))
        #expect(matches(Condition(.subItemCount, .lessThan, .number(10)), s))
        let plain = FileSnapshot(path: "/x/b.txt")
        #expect(!matches(Condition(.subItemCount, .equals, .number(0)), plain) && !matches(Condition(.subItemCount, .equals, .number(0), negated: true), plain))
    }

    @Test func spotlightAttributesCompareAsTextOrNumbers() {
        let ctx = EvaluationContext(metadata: Meta(values: ["kMDItemDurationSeconds": .number(125), "kMDItemAuthors": .list(["Ala", "Ola"]), "kMDItemTitle": .string("")]))
        let s = FileSnapshot(path: "/x/a.mp3")
        #expect(matches(Condition(.other, .greaterThan, .number(100), key: "kMDItemDurationSeconds"), s, ctx))
        #expect(matches(Condition(.other, .equals, .text("125"), key: "kMDItemDurationSeconds"), s, ctx))
        #expect(matches(Condition(.other, .contains, .text("ola"), key: "kMDItemAuthors"), s, ctx))
        #expect(matches(Condition(.other, .isEmpty, .none, key: "kMDItemTitle"), s, ctx))
        #expect(!matches(Condition(.other, .equals, .text("x"), key: "kMDItemNieMa"), s, ctx))                          // brak atrybutu = nieznane
        #expect(!matches(Condition(.other, .equals, .text("x"), negated: true, key: "kMDItemNieMa"), s, ctx))
        #expect(!matches(Condition(.other, .greaterThan, .number(1), key: "kMDItemAuthors"), s, ctx))                    // zły rodzaj wartości
    }

    @Test func conditionScriptsRunOnlyWhenARunnerIsPresentAndUnknownMeansNoMatch() {
        let ok = Scripts(true), bad = Scripts(false), broken = Scripts(nil)
        let c = Condition(.passesShell, .isTrue, .text("exit 0"))
        #expect(matches(c, FileSnapshot(path: "/x"), EvaluationContext(scripts: ok)) && ok.calls == 1)
        #expect(!matches(c, FileSnapshot(path: "/x"), EvaluationContext(scripts: bad)))
        #expect(!matches(Condition(.passesShell, .isTrue, .text("x"), negated: true), FileSnapshot(path: "/x"), EvaluationContext(scripts: broken)))
        #expect(!matches(c) && !matches(Condition(.passesShell, .isTrue, .text("x"), negated: true)))                    // podgląd: bez wykonawcy
    }

    @Test func schemaRejectsBadValuesAndAnUnsetSpotlightKey() {
        #expect(RuleSchema.problem(for: Condition(.other, .equals, .text("x"), key: "")) != nil)
        #expect(RuleSchema.problem(for: Condition(.other, .equals, .text("x"), key: "bad key; rm")) != nil)
        #expect(RuleSchema.problem(for: Condition(.other, .equals, .text("x"), key: "kMDItemKind")) == nil)
        #expect(RuleSchema.problem(for: Condition(.currentTime, .isAfter, .number(1500))) != nil)
        #expect(RuleSchema.problem(for: Condition(.subfolderDepth, .equals, .number(-1))) != nil)
        #expect(RuleSchema.problem(for: Condition(.passesShell, .isTrue, .text("  "))) != nil)
    }

    @Test func yamlKeepsTheKeyAndNewValueKinds() throws {
        let conditions: [Condition] = [
            Condition(.other, .greaterThan, .number(100), key: "kMDItemDurationSeconds"), Condition(.currentTime, .isAfter, .number(540)),
            Condition(.subfolderDepth, .equals, .number(2)), Condition(.passesAppleScript, .isTrue, .text("return true")), Condition(.anyFile, .isTrue),
        ]
        let rule = FileRule(name: "R", conditions: .group(.all, conditions.map { .leaf($0) }), actions: [.trash])
        let again = try FileRuleFile.parse(yaml: FileRuleFile.encode(FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [rule])])))
        #expect(again.folders[0].rules[0].conditions == rule.conditions)
    }

    @Test func processingFillsTheDepthAndPreviewNeverRunsConditionScripts() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/sub/a.txt")
        let history = try FileHistoryStore(path: ":memory:")
        let scripts = Scripts(true)
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history, conditionScripts: scripts)
        let depthRule = FileRule(name: "Głębokość", conditions: .leaf(Condition(.subfolderDepth, .equals, .number(1))), actions: [.addTags(["d"])])
        let scriptRule = FileRule(name: "Skrypt", conditions: .leaf(Condition(.passesShell, .isTrue, .text("exit 0"))), actions: [.addTags(["s"])])
        let folder = WatchedFolder(path: box.path("in"), recursionDepth: 2, previewOnly: false, rules: [depthRule, scriptRule])
        var reserved = Set<String>()
        let preview = processor.process(path: file, in: folder, dryRun: true, reserved: &reserved, force: true)
        #expect(preview.matched.map(\.ruleName) == ["Głębokość"] && scripts.calls == 0)
        var reserved2 = Set<String>()
        let real = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history, conditionScripts: scripts)
        var onlyScript = folder; onlyScript.rules = [scriptRule]
        _ = real.process(path: file, in: onlyScript, dryRun: false, reserved: &reserved2, force: true)
        #expect(scripts.calls == 1)
    }
}
