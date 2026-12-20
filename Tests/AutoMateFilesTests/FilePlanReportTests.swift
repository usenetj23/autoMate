import Foundation
import Testing
@testable import AutoMateFiles

private let folder = WatchedFolder(path: "/d/in", rules: [])

private func outcome(
    _ action: FileAction, source: String = "/d/in/a.pdf", destination: String? = nil, plan: PlanStatus = .willRun,
    status: HistoryStatus? = .previewed, message: String? = nil
) -> ActionOutcome {
    ActionOutcome(planned: PlannedAction(action: action, status: plan, source: source, destination: destination), status: status, message: message, resultPath: nil, historyID: nil)
}

private func result(_ path: String, rule: String = "Faktury", _ outcomes: [ActionOutcome]) -> RuleRunResult {
    RuleRunResult(
        originalPath: path, finalPath: path,
        matched: outcomes.isEmpty ? [] : [MatchedRule(ruleID: UUID(), ruleName: rule, outcomes: outcomes)], failed: false, agingDeadline: nil)
}

private let moveAction = FileAction.move(destination: FilePattern("/d/cel"), conflict: .number)

@Suite struct FilePlanReportTests {
    @Test func oneLinePerActionWithRelativePathRuleActionAndStatus() {
        let r = result("/d/in/a.pdf", [outcome(moveAction, destination: "/d/cel/a.pdf")])
        #expect(FilePlanReport.lines(for: [r], in: folder) == ["a.pdf | Faktury | przenieś → /d/cel/a.pdf | podgląd"])
    }

    @Test func nestedPathsAreRelativeToTheFolderAndOutsidePathsStayFull() {
        let nested = result("/d/in/sub/b.txt", [outcome(.trash, source: "/d/in/sub/b.txt")])
        let outside = result("/inny/c.txt", [outcome(.trash, source: "/inny/c.txt")])
        let lines = FilePlanReport.lines(for: [nested, outside], in: folder)
        #expect(lines == ["sub/b.txt | Faktury | do Kosza | podgląd", "/inny/c.txt | Faktury | do Kosza | podgląd"])
    }

    @Test func everyActionKindHasAPolishDescription() {
        let cases: [(FileAction, String?, String)] = [
            (moveAction, "/d/cel/a.pdf", "przenieś → /d/cel/a.pdf"),
            (.copy(destination: FilePattern("/d/kopie"), conflict: .number), "/d/kopie/a.pdf", "kopiuj → /d/kopie/a.pdf"),
            (.rename(pattern: FilePattern("nowa.pdf"), conflict: .number), "/d/in/nowa.pdf", "zmień nazwę → /d/in/nowa.pdf"),
            (.trash, nil, "do Kosza"),
            (.setColorLabel(ColorLabel(5)), nil, "etykieta 5"),
            (.addTags(["a", "b"]), nil, "dodaj tagi: a, b"),
            (.removeTags(["a"]), nil, "usuń tagi: a"),
            (.unarchive(destination: nil), "/d/in/a", "rozpakuj → /d/in/a"),
            (.open(.defaultApp), nil, "otwórz"),
        ]
        for (action, destination, text) in cases {
            let line = FilePlanReport.lines(for: [result("/d/in/a.pdf", [outcome(action, destination: destination)])], in: folder)
            #expect(line == ["a.pdf | Faktury | \(text) | podgląd"], "\(text)")
        }
    }

    @Test func statusesAreReportedInPolish() {
        let outcomes = [
            outcome(.trash, status: .applied),
            outcome(.trash, status: .failed, message: "Cel już istnieje"),
            outcome(.trash, plan: .skipped("kolizja nazwy"), status: .skipped, message: "kolizja nazwy"),
            outcome(.addTags(["x"]), plan: .noChange("tagi już są"), status: nil),
            outcome(.trash, plan: .blocked("plik zablokowany"), status: .skipped, message: "plik zablokowany"),
        ]
        let lines = FilePlanReport.lines(for: [result("/d/in/a.pdf", outcomes)], in: folder)
        #expect(lines == [
            "a.pdf | Faktury | do Kosza | wykonano",
            "a.pdf | Faktury | do Kosza | błąd: Cel już istnieje",
            "a.pdf | Faktury | do Kosza | pominięto: kolizja nazwy",
            "a.pdf | Faktury | dodaj tagi: x | bez zmian",
            "a.pdf | Faktury | do Kosza | pominięto: plik zablokowany",
        ])
    }

    @Test func unreachedActionsAndUnmatchedFilesProduceNoLines() {
        let unreached = result("/d/in/a.pdf", [outcome(.trash, plan: .notReached, status: nil)])
        let unmatched = result("/d/in/b.pdf", [])
        #expect(FilePlanReport.lines(for: [unreached, unmatched], in: folder).isEmpty)
    }

    @Test func summaryCountsFilesMatchesActionsAndFailures() {
        let a = result("/d/in/a.pdf", [outcome(moveAction, destination: "/d/cel/a.pdf"), outcome(.addTags(["x"]), status: .failed, message: "błąd")])
        let b = result("/d/in/b.pdf", [outcome(.trash, plan: .noChange("nic"), status: nil)])
        let c = result("/d/in/c.pdf", [])
        #expect(FilePlanReport.summary(for: [a, b, c], in: folder) == "/d/in: 3 plików, pasuje 2, akcji 2, błędów 1")
    }

    @Test func emptyRunHasAZeroSummary() {
        #expect(FilePlanReport.summary(for: [], in: folder) == "/d/in: 0 plików, pasuje 0, akcji 0, błędów 0")
    }
}
