import Foundation
import Testing
import AutoMateCore
@testable import AutoMateRules

@Suite("RuleParser")
struct RuleParserTests {
    private let yaml = """
    rules:
      - name: standup-mute
        when:
          all:
            - { key: vpn.connected, is: true }
            - not: { key: calendar.match.standup.active, is: false }
            - { key: vpn.active, contains: "VPN firmowy" }
        for: 5s
        run_on_start: true
        on_enter:
          - shortcut: Wycisz
          - shortcut: { name: Notatka, input: "start" }
          - notify: { title: "Standup", body: "Za chwilę" }
        on_exit:
          - applescript: 'display notification "koniec"'
    """

    @Test("parsuje pełną regułę")
    func fullRule() throws {
        let rules = try RuleParser.parse(yaml: yaml)

        #expect(rules.count == 1)
        let rule = rules[0]
        #expect(rule.name == "standup-mute")
        #expect(rule.hold == .seconds(5))
        #expect(rule.runOnStart)
        #expect(rule.onEnter == [
            .shortcut(name: "Wycisz", input: nil),
            .shortcut(name: "Notatka", input: "start"),
            .notification(title: "Standup", body: "Za chwilę"),
        ])
        #expect(rule.onExit == [.appleScript("display notification \"koniec\"")])
        #expect(rule.keys == ["vpn.connected", "calendar.match.standup.active", "vpn.active"])
    }

    @Test("warunek jest ewaluowalny po sparsowaniu")
    func parsedConditionEvaluates() throws {
        let rule = try RuleParser.parse(yaml: yaml)[0]
        let on: [StateKey: StateValue] = [
            "vpn.connected": true, "calendar.match.standup.active": true,
            "vpn.active": .set(["VPN firmowy"]),
        ]
        #expect(rule.when.evaluate(on))
        #expect(!rule.when.evaluate(on.merging(["vpn.connected": false]) { $1 }))
    }

    @Test("domyślnie: bez for, run_on_start = false, puste akcje")
    func defaults() throws {
        let rule = try RuleParser.parse(yaml: """
        rules:
          - name: r
            when: { key: a, is: 1 }
            on_enter: [ { shortcut: X } ]
        """)[0]
        #expect(rule.hold == nil)
        #expect(!rule.runOnStart)
        #expect(rule.onExit.isEmpty)
    }

    @Test("wartości YAML: bool, int, double, tekst, lista jako zbiór")
    func valueTypes() throws {
        let rule = try RuleParser.parse(yaml: """
        rules:
          - name: r
            when:
              any:
                - { key: a, is: true }
                - { key: b, gt: 3 }
                - { key: c, lt: 2.5 }
                - { key: d, is: "tekst" }
                - { key: e, is: [x, y] }
            on_enter: [ { shortcut: X } ]
        """)[0]
        guard case .any(let items) = rule.when else { Issue.record("oczekiwano any"); return }
        #expect(items == [
            .compare(key: "a", op: .is, value: true),
            .compare(key: "b", op: .gt, value: 3),
            .compare(key: "c", op: .lt, value: .double(2.5)),
            .compare(key: "d", op: .is, value: "tekst"),
            .compare(key: "e", op: .is, value: .set(["x", "y"])),
        ])
    }

    @Test("jednostki czasu: ms, s, m, h")
    func durations() throws {
        func hold(_ text: String) throws -> Duration? {
            try RuleParser.parse(yaml: """
            rules:
              - { name: r, when: { key: a, is: 1 }, for: \(text), on_enter: [ { shortcut: X } ] }
            """)[0].hold
        }
        #expect(try hold("500ms") == .milliseconds(500))
        #expect(try hold("30s") == .seconds(30))
        #expect(try hold("5m") == .seconds(300))
        #expect(try hold("1h") == .seconds(3600))
    }

    @Test("błędy mają ścieżkę do miejsca w pliku", arguments: [
        ("rules: 5", "rules"),
        ("rules:\n  - when: { key: a, is: 1 }\n    on_enter: [ { shortcut: X } ]", "rules[0].name"),
        ("rules:\n  - { name: r, on_enter: [ { shortcut: X } ] }", "rules[0].when"),
        ("rules:\n  - { name: r, when: { key: a }, on_enter: [ { shortcut: X } ] }", "rules[0].when"),
        ("rules:\n  - { name: r, when: { key: a, is: 1, gt: 2 }, on_enter: [ { shortcut: X } ] }", "rules[0].when"),
        ("rules:\n  - { name: r, when: { key: a, is: 1 }, for: 5x, on_enter: [ { shortcut: X } ] }", "rules[0].for"),
        ("rules:\n  - { name: r, when: { key: a, is: 1 } }", "rules[0]"),
        ("rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { nope: X } ] }", "rules[0].on_enter[0]"),
    ])
    func errorsCarryPath(input: String, path: String) {
        do {
            _ = try RuleParser.parse(yaml: input)
            Issue.record("oczekiwano błędu dla: \(input)")
        } catch let error as RuleParseError {
            #expect(error.path == path)
        } catch {
            Issue.record("zły typ błędu: \(error)")
        }
    }

    @Test("nazwy reguł muszą być unikalne")
    func duplicateNames() {
        let input = """
        rules:
          - { name: r, when: { key: a, is: 1 }, on_enter: [ { shortcut: X } ] }
          - { name: r, when: { key: a, is: 1 }, on_enter: [ { shortcut: X } ] }
        """
        #expect(throws: RuleParseError.self) { try RuleParser.parse(yaml: input) }
    }

    @Test("niepoprawny YAML daje RuleParseError, nie crash")
    func malformedYAML() {
        #expect(throws: RuleParseError.self) { try RuleParser.parse(yaml: "rules: [unclosed") }
    }

    // MARK: - Przegląd: ścisła walidacja

    private func parseError(_ yaml: String) -> RuleParseError? {
        do { _ = try RuleParser.parse(yaml: yaml); return nil } catch { return error as? RuleParseError }
    }

    @Test func intermezzoActionIsParsedAndValidated() throws {
        let rules = try RuleParser.parse(yaml: "rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { intermezzo: \"awake/for/2h\" } ] }")
        #expect(rules.first?.onEnter == [.intermezzo(path: "awake/for/2h")])
        for bad in ["debug/flag", "", "postpone", "5"] {
            #expect(parseError("rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { intermezzo: \"\(bad)\" } ] }") != nil, "\(bad)")
        }
        #expect(parseError("rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { intermezzo: { x: 1 } } ] }") != nil)
    }

    private func oneRule(_ extra: String = "", when: String = "{ key: a, is: 1 }") -> String {
        "rules:\n  - { name: r, when: \(when), on_enter: [ { shortcut: X } ]\(extra) }"
    }

    @Test("nieznany klucz reguły (literówka) jest błędem, a nie po cichu pomijany")
    func unknownRuleKey() {
        let error = parseError("rules:\n  - { name: r, when: { key: a, is: 1 }, on_entry: [ { shortcut: X } ], on_exit: [ { shortcut: Y } ] }")
        #expect(error?.path == "rules[0].on_entry")
    }

    @Test("run_on_start musi być bool")
    func runOnStartMustBeBool() {
        #expect(parseError(oneRule(", run_on_start: \"true\""))?.path == "rules[0].run_on_start")
    }

    @Test("for: odrzuca wartości nieskończone i absurdalnie duże")
    func holdBounds() {
        #expect(parseError(oneRule(", for: infs"))?.path == "rules[0].for")
        #expect(parseError(oneRule(", for: 1e300s"))?.path == "rules[0].for")
        #expect(parseError(oneRule(", for: nans"))?.path == "rules[0].for")
        #expect(parseError(oneRule(", for: 0s")) == nil)
    }

    @Test("znacznik czasu w YAML staje się datą")
    func timestampBecomesDate() throws {
        let rule = try RuleParser.parse(yaml: oneRule(when: "{ key: t, lt: 2026-01-01T00:00:00Z }"))[0]
        guard case .compare(_, _, let value) = rule.when, case .date = value else {
            Issue.record("oczekiwano wartości typu date"); return
        }
    }

    @Test("operatory porównań wymagają liczby lub daty, contains tekstu, exists wartości logicznej")
    func operatorValueTypes() {
        #expect(parseError(oneRule(when: "{ key: a, gt: \"x\" }"))?.path == "rules[0].when")
        #expect(parseError(oneRule(when: "{ key: a, contains: 5 }"))?.path == "rules[0].when")
        #expect(parseError(oneRule(when: "{ key: a, contains: [x, y] }"))?.path == "rules[0].when")
        #expect(parseError(oneRule(when: "{ key: a, exists: 1 }"))?.path == "rules[0].when")
        #expect(parseError(oneRule(when: "{ key: a, exists: false }")) == nil)
    }

    @Test("ścieżki błędów w zagnieżdżonych warunkach")
    func nestedPaths() {
        let error = parseError("""
        rules:
          - { name: ok, when: { key: a, is: 1 }, on_enter: [ { shortcut: X } ] }
          - name: r
            when:
              all:
                - { key: a, is: 1 }
                - { key: b }
            on_enter: [ { shortcut: X } ]
        """)
        #expect(error?.path == "rules[1].when.all[1]")
    }

    @Test("akcje bez wymaganych pól są błędem")
    func incompleteActions() {
        #expect(parseError("rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { shortcut: { input: x } } ] }")?.path == "rules[0].on_enter[0]")
        #expect(parseError("rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ { notify: { body: x } } ] }")?.path == "rules[0].on_enter[0]")
    }

    // MARK: - Ścisłość akcji

    @Test("akcje: nieznane klucze, zły typ pól i puste teksty to błąd ze ścieżką")
    func strictActions() {
        let bad = [
            "{ notify: { title: X, bodyy: Y } }",
            "{ notify: { title: X, body: 5 } }",
            "{ notify: { title: \"\" } }",
            "{ shortcut: { name: S, input: 42 } }",
            "{ shortcut: { name: S, inputt: x } }",
            "{ shortcut: \"\" }",
            "{ shortcut: { name: \"\" } }",
            "{ applescript: \"\" }",
        ]
        for action in bad {
            let yaml = "rules:\n  - { name: r, when: { key: a, is: 1 }, on_enter: [ \(action) ] }"
            #expect(parseError(yaml)?.path == "rules[0].on_enter[0]", "powinno odrzucić: \(action)")
        }
    }
}
