import Foundation
import Testing
@testable import AutoMateFiles

private let folderID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let operations: FSBoxOperations
    let processor: FileRuleProcessor

    init(now: Date = t0) throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        operations = FSBoxOperations(trashFolder: box.path("kosz"))
        processor = FileRuleProcessor(
            operations: operations, history: history, now: { now },
            planner: FilePlanner(exists: { [operations] in operations.exists($0) }, renderer: PatternRenderer(calendar: .current, locale: Locale(identifier: "pl_PL"))))
    }

    func folder(_ rules: [FileRule], previewOnly: Bool = false) -> WatchedFolder {
        WatchedFolder(id: folderID, path: box.path("in"), previewOnly: previewOnly, rules: rules)
    }

    func process(_ path: String, _ folder: WatchedFolder, dryRun: Bool = false) -> RuleRunResult {
        var reserved = Set<String>()
        return processor.process(path: path, in: folder, dryRun: dryRun, reserved: &reserved)
    }
}

private func nameContains(_ text: String) -> ConditionNode { .leaf(Condition(.name, .contains, .text(text))) }

@Suite struct FileRuleProcessorTests {
    @Test func theFirstMatchingRuleRunsAndStopsTheRest() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/faktura.pdf")
        let folder = rig.folder([
            FileRule(name: "Inne", conditions: nameContains("umowa"), actions: [.addTags(["umowa"])]),
            FileRule(name: "Faktury", conditions: nameContains("faktura"), actions: [.move(destination: FilePattern(rig.box.path("faktury")), conflict: .number)]),
            FileRule(name: "Wszystko", conditions: .always, actions: [.addTags(["reszta"])]),
        ])
        let result = rig.process(file, folder)
        #expect(result.matched.map(\.ruleName) == ["Faktury"])
        #expect(result.finalPath == rig.box.path("faktury/faktura.pdf"))
        #expect(rig.box.exists("faktury/faktura.pdf") && !rig.box.exists("in/faktura.pdf"))
        #expect(rig.operations.tags(at: rig.box.path("faktury/faktura.pdf")).isEmpty)
    }

    @Test func continueMatchingPassesTheUpdatedPathToTheNextRule() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([
            FileRule(name: "Zmień nazwę", conditions: nameContains("a"), actions: [.rename(pattern: FilePattern("raport.txt"), conflict: .number)], continueMatching: true),
            FileRule(name: "Po nowej nazwie", conditions: nameContains("raport"), actions: [.addTags(["raport"])]),
        ])
        let result = rig.process(file, folder)
        #expect(result.matched.map(\.ruleName) == ["Zmień nazwę", "Po nowej nazwie"])
        #expect(result.finalPath == rig.box.path("in/raport.txt"))
        #expect(rig.operations.tags(at: rig.box.path("in/raport.txt")) == ["raport"])
    }

    @Test func disabledAndBlockedRulesAreSkipped() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([
            FileRule(name: "Wyłączona", enabled: false, conditions: .always, actions: [.addTags(["x"])]),
            FileRule(name: "Zablokowana", conditions: .always, actions: [.addTags(["y"])], blockedReasons: ["nieznany warunek"]),
        ])
        #expect(rig.process(file, folder).matched.isEmpty)
        #expect(rig.operations.tags(at: file).isEmpty)
    }

    @Test func dateLastMatchedMakesAFileNewOnlyOnce() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([FileRule(name: "Nowe", conditions: .leaf(Condition(.dateAdded, .isAfterLastMatched)), actions: [.setColorLabel(ColorLabel(5))])])
        #expect(rig.process(file, folder).matched.count == 1)
        #expect(rig.operations.colorLabel(at: file) == 5)
        try rig.operations.setColorLabel(0, at: file)
        #expect(rig.process(file, folder).matched.isEmpty)                       // ten sam plik, nie jest już „nowy”
        #expect(rig.operations.colorLabel(at: file) == 0)
    }

    @Test func aDryRunChangesNothingAndDoesNotConsumeTheMatch() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([FileRule(name: "Nowe", conditions: .leaf(Condition(.dateAdded, .isAfterLastMatched)), actions: [.move(destination: FilePattern(rig.box.path("dalej")), conflict: .number)])])
        let preview = rig.process(file, folder, dryRun: true)
        #expect(preview.matched.first?.outcomes.first?.status == .previewed)
        #expect(rig.box.exists("in/a.txt") && !rig.box.exists("dalej/a.txt"))
        #expect(preview.finalPath == file)
        #expect(rig.process(file, folder).matched.count == 1)                    // podgląd nie „zużył” dopasowania
        #expect(rig.box.exists("dalej/a.txt"))
    }

    @Test func aFileThatLeavesTheFolderEndsTheChain() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([
            FileRule(name: "Do kosza", conditions: .always, actions: [.trash], continueMatching: true),
            FileRule(name: "Po koszu", conditions: .always, actions: [.addTags(["x"])]),
        ])
        let result = rig.process(file, folder)
        #expect(result.matched.map(\.ruleName) == ["Do kosza"])
        #expect(result.finalPath == nil)
        #expect(rig.box.exists("kosz/a.txt"))
    }

    @Test func aFailureStopsTheChainAndIsReported() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        rig.operations.failMove(to: rig.box.path("dalej/a.txt"))
        let folder = rig.folder([
            FileRule(name: "Przenieś", conditions: .always, actions: [.move(destination: FilePattern(rig.box.path("dalej")), conflict: .number)], continueMatching: true),
            FileRule(name: "Dalej", conditions: .always, actions: [.addTags(["x"])]),
        ])
        let result = rig.process(file, folder)
        #expect(result.failed)
        #expect(result.matched.map(\.ruleName) == ["Przenieś"])                  // następna reguła się nie wykonała
        #expect(result.finalPath == file && rig.box.exists("in/a.txt") && rig.operations.tags(at: file).isEmpty)
        #expect(try rig.history.entries().first?.status == .failed)
    }

    @Test func aMissingFileIsAnEmptyResult() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let folder = rig.folder([FileRule(name: "R", conditions: .always, actions: [.addTags(["x"])])])
        let result = rig.process(rig.box.path("in/brak.txt"), folder)
        #expect(result.matched.isEmpty && result.finalPath == nil && !result.failed)
    }

    @Test func filesInOneBatchDoNotCollideOnTheSameTarget() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let a = try rig.box.file("in/a/x.txt", "A"), b = try rig.box.file("in/b/x.txt", "B")
        let folder = rig.folder([FileRule(name: "R", conditions: .always, actions: [.move(destination: FilePattern(rig.box.path("cel")), conflict: .number)])])
        var reserved = Set<String>()
        _ = rig.processor.process(path: a, in: folder, dryRun: true, reserved: &reserved)
        let second = rig.processor.process(path: b, in: folder, dryRun: true, reserved: &reserved)
        #expect(second.matched.first?.outcomes.first?.planned.destination == rig.box.path("cel/x 2.txt"))
    }

    @Test func theResultReportsWhenTimeWillChangeTheOutcome() throws {
        let added = Date()
        let rig = try Rig(now: added); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let week = RelativeDuration(amount: 1, unit: .week)
        let folder = rig.folder([FileRule(name: "Stare", conditions: .leaf(Condition(.dateAdded, .inLast, .duration(week), negated: true)), actions: [.trash])])
        let result = rig.process(file, folder)
        #expect(result.matched.isEmpty)                                          // świeży plik: jeszcze nie pasuje
        let deadline = try #require(result.agingDeadline)
        #expect(deadline > added && deadline < added.addingTimeInterval(8 * 86_400))
    }

    @Test func rulesWithoutTimeConditionsLeaveNoDeadline() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let folder = rig.folder([FileRule(name: "R", conditions: nameContains("zzz"), actions: [.trash])])
        #expect(rig.process(file, folder).agingDeadline == nil)
    }
}
