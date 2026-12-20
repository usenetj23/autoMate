import AutoMateApp
import AutoMateFiles
import Foundation
import Testing
@testable import AutoMateUI

@MainActor
@Suite struct FolderChecksModelTests {
    final class ChecksService: FileRulesServing, @unchecked Sendable {
        var all: [RuleCheck] = []
        func load() -> LoadedFileRules { LoadedFileRules(set: FileRuleSet()) }
        func save(_ set: FileRuleSet) async throws {}
        func status() async -> FileRuleHost.Status { FileRuleHost.Status() }
        func plan(folderID: UUID) async -> [RuleRunResult] { [] }
        func run(folderID: UUID) async -> FileRunOutcome { FileRunOutcome(results: [], executed: false) }
        func history(_ filter: HistoryFilter, limit: Int) throws -> [HistoryEntry] { [] }
        func undo(entryID: Int64) -> UndoResult { UndoResult(entryID: entryID, status: .undone, message: nil) }
        func undoBatch(_ batchID: UUID) -> [UndoResult] { [] }
        func clearHistory() throws -> Int { 0 }
        func checks(folderID: UUID, outcome: RuleCheckOutcome?, limit: Int) throws -> [RuleCheck] {
            Array(all.filter { outcome == nil || $0.outcome == outcome }.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
        }
    }

    private func check(_ n: Int, outcome: RuleCheckOutcome = .notMatched) -> RuleCheck {
        RuleCheck(id: Int64(n), timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(n)), folderID: UUID(), ruleID: UUID(), ruleName: "R",
                  path: "/d/f\(n)", modified: nil, outcome: outcome)
    }

    @Test func theFolderListShowsOnlyTheNewestFewAndOffersTheFullHistory() async {
        let service = ChecksService()
        service.all = (1...40).map { check($0) }
        let model = FolderChecksModel(folderID: UUID(), service: service)
        await model.refresh()
        #expect(model.recent.count == FolderChecksModel.recentCount)
        #expect(model.recent.first?.id == 40 && !model.recent.map(\.id).contains(1))
        #expect(model.hasOlder)
    }

    @Test func aShortHistoryOffersNoFullView() async {
        let service = ChecksService()
        service.all = (1...5).map { check($0) }
        let model = FolderChecksModel(folderID: UUID(), service: service)
        await model.refresh()
        #expect(!model.hasOlder && model.recent.count == 5)
    }

    @Test func theFullHistoryLoadsOlderPagesAndResetsOnClose() async {
        let service = ChecksService()
        service.all = (1...700).map { check($0) }
        let model = FolderChecksModel(folderID: UUID(), service: service)
        await model.openFull()
        #expect(model.isShowingFull && model.checks.count == FolderChecksModel.pageSize && model.hasMoreOlder)
        await model.loadOlder()
        await model.loadOlder()
        #expect(model.checks.count == 700 && !model.hasMoreOlder)
        await model.closeFull()
        #expect(!model.isShowingFull && model.checks.count == FolderChecksModel.pageSize)
    }

    @Test func theSummaryCountsTheLoadedChecksAndSaysHowMany() async {
        let service = ChecksService()
        service.all = [check(1, outcome: .matched), check(2), check(3)]
        let model = FolderChecksModel(folderID: UUID(), service: service)
        await model.refresh()
        #expect(model.summary == "z ostatnich 3: pasuje 1, nie pasuje 2, nieznane 0, już zadziałała 0")
    }
}
