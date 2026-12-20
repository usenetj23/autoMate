import Testing
@testable import AutoMateCore

@Suite("StateUpdate")
struct StateUpdateTests {
    @Test("scalenie: późniejsza wartość wygrywa")
    func laterValueWins() {
        let merged = StateUpdate.set("a", 1).merged(with: .set("a", 2))
        #expect(merged.values == ["a": 2])
        #expect(merged.removed.isEmpty)
    }

    @Test("scalenie: usunięcie po ustawieniu usuwa klucz")
    func removeAfterSet() {
        let merged = StateUpdate.set("a", 1).merged(with: .remove("a"))
        #expect(merged.values.isEmpty)
        #expect(merged.removed == ["a"])
    }

    @Test("scalenie: ustawienie po usunięciu przywraca klucz")
    func setAfterRemove() {
        let merged = StateUpdate.remove("a").merged(with: .set("a", true))
        #expect(merged.values == ["a": true])
        #expect(merged.removed.isEmpty)
    }

    @Test("scalenie zachowuje niezależne klucze")
    func independentKeysSurvive() {
        let merged = StateUpdate.set("a", 1).merged(with: .set("b", "x"))
        #expect(merged.values == ["a": 1, "b": "x"])
    }

    @Test("pusty update jest pusty")
    func emptiness() {
        #expect(StateUpdate().isEmpty)
        #expect(!StateUpdate.remove("a").isEmpty)
    }
}
