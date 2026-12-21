import AutoMateApp
import AutoMateFiles
import Foundation
import Testing

@testable import AutoMateUI

private func result(_ path: String, _ outcomes: [ActionOutcome]) -> RuleRunResult {
    RuleRunResult(originalPath: path, finalPath: path, matched: outcomes.isEmpty ? [] : [MatchedRule(ruleID: UUID(), ruleName: "Faktury", outcomes: outcomes)], failed: false, agingDeadline: nil)
}
private func outcome(_ action: FileAction = .trash, _ status: HistoryStatus?, plan: PlanStatus = .willRun, message: String? = nil) -> ActionOutcome {
    ActionOutcome(planned: PlannedAction(action: action, status: plan, source: "/d/in/a.pdf"), status: status, message: message)
}

@MainActor @Suite struct FilePreviewModelTests {
    private let folder = WatchedFolder(path: "/d/in", previewOnly: false)

    @Test func refreshLoadsRowsAndASummaryFromThePlan() async {
        let service = FakeFileRules()
        service.planResults = [result("/d/in/a.pdf", [outcome(.trash, .previewed)]), result("/d/in/b.pdf", [])]
        let model = FilePreviewModel(folder: folder, service: service)
        await model.refresh()
        #expect(model.rows.count == 1 && model.rows[0].path == "a.pdf" && model.rows[0].isChange)
        #expect(model.summary == "/d/in: 2 plików, pasuje 1, akcji 1, błędów 0")
        #expect(!model.isLoading && model.lastRunWasExecuted == nil)
    }

    @Test func runningARealFolderNeedsConfirmationAndThenExecutes() async {
        let service = FakeFileRules()
        service.planResults = [result("/d/in/a.pdf", [outcome(.trash, .applied)])]
        let model = FilePreviewModel(folder: folder, service: service)
        await model.requestRun()
        #expect(model.isConfirmingRun && model.lastRunWasExecuted == nil)             // jeszcze nic nie zrobiono
        await model.confirmRun()
        #expect(!model.isConfirmingRun && model.lastRunWasExecuted == true && model.rows.first?.status == "wykonano")
    }

    // SwiftUI zamyka alert przez binding (→ `cancelRun`) ZANIM wystartuje `Task` przycisku „Uruchom”: potwierdzenie nie może
    // zależeć od flagi, którą zamknięcie już wyzerowało (inaczej „Uruchom” nic nie robi).
    @Test func confirmingWorksAfterTheAlertHasAlreadyDismissedItself() async {
        let service = FakeFileRules()
        service.planResults = [result("/d/in/a.pdf", [outcome(.trash, .applied)])]
        let model = FilePreviewModel(folder: folder, service: service)
        await model.requestRun()
        model.cancelRun()                                                                   // binding alertu: isPresented = false
        await model.confirmRun()                                                            // akcja przycisku
        #expect(model.lastRunWasExecuted == true)
    }

    @Test func aPreviewOnlyFolderRunsWithoutAskingAndSaysNothingChanged() async {
        let service = FakeFileRules()
        service.runExecuted = false
        service.planResults = [result("/d/in/a.pdf", [outcome(.trash, .previewed)])]
        let model = FilePreviewModel(folder: WatchedFolder(path: "/d/in", previewOnly: true), service: service)
        await model.requestRun()
        #expect(!model.isConfirmingRun && model.lastRunWasExecuted == false)
        #expect(model.message?.contains("podglądu") == true)
    }

    @Test func theConfirmationFollowsTheCurrentStateOfTheFolderNotASnapshot() async {
        // recenzja: podgląd utworzony, gdy folder był w trybie podglądu; potem tryb wyłączono. „Uruchom teraz” ma wtedy pytać.
        var live = WatchedFolder(path: "/d/in", previewOnly: true)
        let service = FakeFileRules()
        let model = FilePreviewModel(folder: live, service: service, currentFolder: { live })
        live.previewOnly = false
        await model.requestRun()
        #expect(model.isConfirmingRun && model.lastRunWasExecuted == nil)
    }

    @Test func cancellingTheConfirmationRunsNothing() async {
        let model = FilePreviewModel(folder: folder, service: FakeFileRules())
        await model.requestRun()
        model.cancelRun()
        #expect(!model.isConfirmingRun && model.lastRunWasExecuted == nil)
    }

    @Test func runningIsBlockedWhileTheRuleFormHasUnsavedChanges() async {
        let model = FilePreviewModel(folder: folder, service: FakeFileRules())
        model.hasUnsavedChanges = true
        #expect(!model.canRun)
        await model.requestRun()
        #expect(!model.isConfirmingRun && model.message?.contains("zapisz") == true)
        model.hasUnsavedChanges = false
        #expect(model.canRun)
    }

    @Test func aMissingRunnableFolderFallsBackToTheInitialSnapshot() async {
        let model = FilePreviewModel(folder: folder, service: FakeFileRules(), currentFolder: { nil })
        await model.requestRun()
        #expect(model.isConfirmingRun)                                                    // folder z wykonaniem: pyta
    }
}

@MainActor @Suite struct FileHistoryModelTests {
    final class HistoryService: FileRulesServing, @unchecked Sendable {
        var entries: [HistoryEntry] = []
        var undone: [Int64] = []
        var cleared = 0
        var undoStatus = UndoResult.Status.undone
        func load() -> LoadedFileRules { LoadedFileRules(set: FileRuleSet()) }
        func save(_ set: FileRuleSet) async throws {}
        func status() async -> FileRuleHost.Status { FileRuleHost.Status() }
        func plan(folderID: UUID) async -> [RuleRunResult] { [] }
        func run(folderID: UUID) async -> FileRunOutcome { FileRunOutcome(results: [], executed: false) }
        func history(_ filter: HistoryFilter, limit: Int) throws -> [HistoryEntry] {
            Array(entries.filter { filter.status == nil || $0.status == filter.status }.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
        }
        func undo(entryID: Int64) -> UndoResult { undone.append(entryID); return UndoResult(entryID: entryID, status: undoStatus, message: undoStatus == .refused ? "Reguła „R” od razu przeniosłaby plik z powrotem." : nil) }
        func undoBatch(_ batchID: UUID) -> [UndoResult] { entries.filter { $0.batchID == batchID && $0.undoable }.compactMap(\.id).map { undo(entryID: $0) } }
        func clearHistory() throws -> Int { cleared += 1; let n = entries.count; entries = []; return n }
    }

    private func entry(_ id: Int64, batch: UUID, status: HistoryStatus = .applied, undoable: Bool = true) -> HistoryEntry {
        HistoryEntry(id: id, timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)), batchID: batch, folderID: UUID(), ruleID: UUID(), ruleName: "R",
                     action: "move", sourcePath: "/d/in/a", destinationPath: "/d/out/a", status: status, undoable: undoable)
    }

    @Test func refreshLoadsAndGroupsEntriesByBatchNewestFirst() async {
        let service = HistoryService()
        let b1 = UUID(), b2 = UUID()
        service.entries = [entry(1, batch: b1), entry(2, batch: b1), entry(3, batch: b2)]
        let model = FileHistoryModel(service: service)
        await model.refresh()
        #expect(model.entries.count == 3)
        #expect(model.batches.map(\.id) == [b2, b1] && model.batches[1].entries.count == 2)
    }

    @Test func theMainListShowsOnlyTheNewestFewEntriesAndTheFullLogHasAll() async {
        let service = HistoryService()
        service.entries = (1...40).map { entry(Int64($0), batch: UUID()) }
        let model = FileHistoryModel(service: service)
        await model.refresh()
        #expect(model.batches.flatMap(\.entries).count == FileHistoryModel.recentCount)
        #expect(model.batches.flatMap(\.entries).map(\.id).contains(40) && !model.batches.flatMap(\.entries).map(\.id).contains(1))
        #expect(model.hasOlderEntries)
        #expect(model.allBatches.flatMap(\.entries).count == 40)
    }

    @Test func aShortHistoryOffersNoFullLog() async {
        let service = HistoryService()
        service.entries = (1...5).map { entry(Int64($0), batch: UUID()) }
        let model = FileHistoryModel(service: service)
        await model.refresh()
        #expect(!model.hasOlderEntries && model.batches.flatMap(\.entries).count == 5)
    }

    @Test func theFullLogLoadsOlderPagesOnDemandAndResetsOnClose() async {
        let service = HistoryService()
        service.entries = (1...700).map { entry(Int64($0), batch: UUID()) }
        let model = FileHistoryModel(service: service)
        await model.openFullLog()
        #expect(model.isShowingFullLog && model.entries.count == FileHistoryModel.pageSize && model.hasMoreOlder)
        await model.loadOlder()
        #expect(model.entries.count == 2 * FileHistoryModel.pageSize)
        await model.loadOlder()
        #expect(model.entries.count == 700 && !model.hasMoreOlder)
        await model.closeFullLog()
        #expect(!model.isShowingFullLog && model.entries.count == FileHistoryModel.pageSize)
    }

    @Test func theStatusFilterNarrowsTheList() async {
        let service = HistoryService()
        let b = UUID()
        service.entries = [entry(1, batch: b), entry(2, batch: b, status: .failed, undoable: false)]
        let model = FileHistoryModel(service: service)
        model.statusFilter = .failed
        await model.refresh()
        #expect(model.entries.map(\.id) == [2])
    }

    @Test func undoingReportsTheOutcomeAndRefreshes() async {
        let service = HistoryService()
        service.entries = [entry(1, batch: UUID())]
        let model = FileHistoryModel(service: service)
        await model.refresh()
        await model.undo(try! #require(model.entries.first))
        #expect(service.undone == [1] && model.message == "Cofnięto.")
        service.undoStatus = .refused
        await model.undo(model.entries[0])
        #expect(model.message?.contains("od razu przeniosłaby") == true)
    }

    @Test func undoingABatchSummarisesTheResults() async {
        let service = HistoryService()
        let batch = UUID()
        service.entries = [entry(1, batch: batch), entry(2, batch: batch), entry(3, batch: batch, undoable: false)]
        let model = FileHistoryModel(service: service)
        await model.refresh()
        await model.undoBatch(batch)
        #expect(service.undone.sorted() == [1, 2] && model.message == "Cofnięto 2 z 2 wpisów.")
    }

    @Test func onlyAppliedUndoableEntriesOfferUndo() {
        let b = UUID()
        let model = FileHistoryModel(service: HistoryService())
        #expect(model.canUndo(entry(1, batch: b)))
        #expect(!model.canUndo(entry(2, batch: b, undoable: false)) && !model.canUndo(entry(3, batch: b, status: .previewed)))
        #expect(!model.canUndo(entry(4, batch: b, status: .undone)))
    }

    @Test func clearingTheHistoryNeedsAConfirmation() async {
        let service = HistoryService()
        service.entries = [entry(1, batch: UUID())]
        let model = FileHistoryModel(service: service)
        await model.refresh()
        model.requestClear()
        #expect(model.isConfirmingClear && service.cleared == 0)
        await model.confirmClear()
        #expect(service.cleared == 1 && model.entries.isEmpty && !model.isConfirmingClear && model.message == "Wyczyszczono 1 wpisów dziennika.")
        model.requestClear(); model.cancelClear()
        #expect(!model.isConfirmingClear && service.cleared == 1)
        model.requestClear(); model.cancelClear(); await model.confirmClear()            // kolejność SwiftUI: zamknięcie, potem przycisk
        #expect(service.cleared == 2)
    }
}
