import Foundation
import Testing
import AutoMateCore
@testable import AutoMateRules

@Suite("Condition")
struct ConditionTests {
    private func leaf(_ key: String, _ op: Condition.Operator, _ value: StateValue? = nil) -> Condition {
        .compare(key: StateKey(key), op: op, value: value)
    }

    @Test("is: równość wartości")
    func isEquals() {
        let c = leaf("vpn.connected", .is, true)
        #expect(c.evaluate(["vpn.connected": true]))
        #expect(!c.evaluate(["vpn.connected": false]))
    }

    @Test("brak klucza: porównania są fałszywe, także is_not")
    func missingKeyIsFalse() {
        #expect(!leaf("a", .is, true).evaluate([:]))
        #expect(!leaf("a", .isNot, true).evaluate([:]))
        #expect(!leaf("a", .gt, 1).evaluate([:]))
    }

    @Test("exists sprawdza obecność klucza")
    func exists() {
        #expect(leaf("a", .exists, true).evaluate(["a": 1]))
        #expect(!leaf("a", .exists, true).evaluate([:]))
        #expect(leaf("a", .exists, false).evaluate([:]))
    }

    @Test("porównania liczbowe int i double, niezgodne typy dają false")
    func numeric() {
        #expect(leaf("n", .gt, 5).evaluate(["n": 6]))
        #expect(leaf("n", .gte, 5).evaluate(["n": .double(5.0)]))
        #expect(leaf("n", .lt, 5).evaluate(["n": 4]))
        #expect(!leaf("n", .lt, 5).evaluate(["n": "4"]))
    }

    @Test("contains: element zbioru lub podciąg tekstu, bez rozróżniania wielkości liter")
    func contains() {
        #expect(leaf("vpn.active", .contains, "VPN firmowy").evaluate(["vpn.active": .set(["VPN firmowy"])]))
        #expect(!leaf("vpn.active", .contains, "x").evaluate(["vpn.active": .set(["VPN firmowy"])]))
        #expect(leaf("ssid", .contains, "biuro").evaluate(["ssid": "Sieć BIURO 5G"]))
    }

    @Test("all / any / not")
    func combinators() {
        let t = leaf("t", .is, true), f = leaf("f", .is, true)
        let state: [StateKey: StateValue] = ["t": true, "f": false]
        #expect(Condition.all([t, t]).evaluate(state))
        #expect(!Condition.all([t, f]).evaluate(state))
        #expect(Condition.any([f, t]).evaluate(state))
        #expect(!Condition.any([f, f]).evaluate(state))
        #expect(Condition.not(f).evaluate(state))
        #expect(Condition.all([]).evaluate(state))          // pusty all = prawda
        #expect(!Condition.any([]).evaluate(state))         // pusty any = fałsz
    }

    @Test("keys zbiera klucze ze wszystkich liści")
    func keys() {
        let c = Condition.all([leaf("a", .is, 1), .not(.any([leaf("b", .exists, true), leaf("c", .gt, 2)]))])
        #expect(c.keys == ["a", "b", "c"])
    }
}
