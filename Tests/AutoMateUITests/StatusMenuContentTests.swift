import Testing

@testable import AutoMateUI

@Suite struct StatusMenuContentTests {
    @Test func showsCountPauseTitleAndNoErrorsWhenAllIsWell() {
        let content = StatusMenuContent.make(activeCount: 3, errors: [], paused: false)
        #expect(content.activeLine == "Aktywne wyzwalacze: 3")
        #expect(content.errorLines.isEmpty)
        #expect(content.pauseTitle == "Wstrzymaj")
    }

    @Test func pausedOffersResume() {
        #expect(StatusMenuContent.make(activeCount: 0, errors: [], paused: true).pauseTitle == "Wznów")
    }

    @Test func multilineErrorsAreCutToTheFirstLine() {
        let content = StatusMenuContent.make(activeCount: 1, errors: ["triggers.yaml: zły klucz\nlinia 2\nlinia 3"], paused: false)
        #expect(content.errorLines == ["Błąd: triggers.yaml: zły klucz"])
    }

    @Test func longErrorsAreShortenedWithAnEllipsis() {
        let long = String(repeating: "x", count: 200)
        let line = StatusMenuContent.make(activeCount: 1, errors: [long], paused: false).errorLines[0]
        #expect(line.hasPrefix("Błąd: ") && line.hasSuffix("…"))
        #expect(line.count == "Błąd: ".count + 90 + 1)
    }

    @Test func everyErrorGetsALine() {
        let content = StatusMenuContent.make(activeCount: 0, errors: ["a", "b"], paused: false)
        #expect(content.errorLines == ["Błąd: a", "Błąd: b"])
    }
}
