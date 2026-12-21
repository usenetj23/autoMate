import AutoMateApp
import AutoMateFiles
import Foundation
import Testing

@testable import AutoMateUI

/// Atrapa usługi: trzyma zestaw w pamięci, zapisuje do niego i liczy zapisy; błąd zapisu na życzenie.
final class FakeFileRules: FileRulesServing, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: FileRuleSet
    private var loadFailure: String?
    private(set) var saves = 0
    var saveFailure: String?
    /// Gdy ustawiona, każdy zapis czeka na tę bramkę (test wymusza nakładanie się operacji).
    var saveGate: (@Sendable () async -> Void)?
    /// Zewnętrzna zmiana pliku na dysku (poza programem).
    func changeOnDisk(_ set: FileRuleSet) { lock.withLock { stored = set } }
    var statuses: [UUID: FolderStatus] = [:]
    var planResults: [RuleRunResult] = []
    var runExecuted = true

    init(_ set: FileRuleSet = FileRuleSet(), loadError: String? = nil) { stored = set; loadFailure = loadError }

    var saved: FileRuleSet { lock.withLock { stored } }
    func load() -> LoadedFileRules { LoadedFileRules(set: lock.withLock { stored }, error: loadFailure) }
    func save(_ set: FileRuleSet) async throws {
        if let gate = saveGate { await gate() }
        if let failure = saveFailure { throw FakeError(message: failure) }
        lock.withLock { stored = set; saves += 1 }
    }
    func status() async -> FileRuleHost.Status { FileRuleHost.Status(error: nil, folders: statuses) }
    func plan(folderID: UUID) async -> [RuleRunResult] { planResults }
    func run(folderID: UUID) async -> FileRunOutcome { FileRunOutcome(results: planResults, executed: runExecuted) }
    func history(_ filter: HistoryFilter, limit: Int) throws -> [HistoryEntry] { [] }
    func undo(entryID: Int64) -> UndoResult { UndoResult(entryID: entryID, status: .undone, message: nil) }
    func undoBatch(_ batchID: UUID) -> [UndoResult] { [] }
    func clearHistory() throws -> Int { 0 }
}

struct FakeError: Error, CustomStringConvertible { var message: String; var description: String { message } }

private func rule(_ name: String, enabled: Bool = true) -> FileRule {
    FileRule(name: name, enabled: enabled, conditions: .always, actions: [.addTags(["x"])])
}

@MainActor @Suite struct FileRulesModelTests {
    private func model(_ folders: [WatchedFolder] = [], loadError: String? = nil) -> (FileRulesModel, FakeFileRules) {
        let service = FakeFileRules(FileRuleSet(folders: folders), loadError: loadError)
        return (FileRulesModel(service: service), service)
    }

    // MARK: odświeżenie po zmianie pliku poza programem (np. przejęcie z synchronizacji)

    @Test func refreshFromDiskPicksUpRulesAdoptedAfterTheModelWasCreated() async {
        let (model, service) = model()                                              // Mac bez reguł, model już wczytany
        #expect(model.set.folders.isEmpty)
        service.changeOnDisk(FileRuleSet(folders: [WatchedFolder(path: "/tmp/a", rules: [rule("R")])]))
        await model.refreshFromDisk()
        #expect(model.set.folders.count == 1 && model.set.folders[0].rules.count == 1)
    }

    @Test func refreshFromDiskDoesNotDiscardAnOpenEditor() async {
        let folder = WatchedFolder(path: "/tmp/a", rules: [rule("R")])
        let (model, service) = model([folder])
        model.select(.rule(folder: folder.id, rule: folder.rules[0].id))
        #expect(model.editor != nil)
        service.changeOnDisk(FileRuleSet())
        await model.refreshFromDisk()
        #expect(model.set.folders.count == 1 && model.editor != nil)                // edytor otwarty: nie ruszamy zestawu
    }

    @Test func refreshFromDiskKeepsTheModelWhenTheFileIsBroken() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let service = FakeFileRules(FileRuleSet(folders: [folder]), loadError: "zły YAML")
        let model = FileRulesModel(service: service)
        await model.refreshFromDisk()
        #expect(model.set.folders.count == 1 && model.loadError == "zły YAML")
    }

    // MARK: foldery

    @Test func aNewFolderStartsEnabledInPreviewAndIsSelected() async {
        let (model, service) = model()
        await model.addFolder(path: "~/Downloads")
        let folder = model.set.folders[0]
        #expect(folder.path == "~/Downloads" && folder.enabled && folder.previewOnly && folder.rules.isEmpty)
        #expect(model.route == .folder(folder.id) && service.saved.folders.count == 1)
    }

    @Test func invalidAndDuplicateFolderPathsAreRejectedWithAMessage() async {
        let (model, _) = model([WatchedFolder(path: "~/Downloads")])
        await model.addFolder(path: "wzgledna/sciezka")
        #expect(model.set.folders.count == 1 && model.saveError != nil)
        await model.addFolder(path: "/")
        #expect(model.set.folders.count == 1)
        await model.addFolder(path: "~/Downloads/")                                // ta sama ścieżka z ukośnikiem
        #expect(model.set.folders.count == 1 && model.saveError?.contains("już") == true)
    }

    @Test func removingAFolderClearsTheSelectionAndSaves() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        model.select(.folder(folder.id))
        await model.removeFolder(folder.id)
        #expect(model.set.folders.isEmpty && model.route == .none && service.saved.folders.isEmpty)
    }

    @Test func enabledAndDepthAreChangedAndDepthIsClamped() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        await model.setFolderEnabled(folder.id, false)
        await model.setRecursionDepth(folder.id, 99)
        #expect(service.saved.folders[0].enabled == false && service.saved.folders[0].recursionDepth == 8)
        await model.setRecursionDepth(folder.id, -3)
        #expect(service.saved.folders[0].recursionDepth == 0)
    }

    @Test func leavingPreviewModeNeedsAnExplicitConfirmation() async {
        let folder = WatchedFolder(path: "/tmp/a", previewOnly: true, rules: [rule("R")])
        let (model, service) = model([folder])
        await model.requestPreviewOnly(folder.id, false)
        #expect(model.pendingExecutionFolder == folder.id && service.saved.folders[0].previewOnly)   // jeszcze podgląd
        await model.confirmExecution(folder.id)
        #expect(model.pendingExecutionFolder == nil && service.saved.folders[0].previewOnly == false)
        await model.requestPreviewOnly(folder.id, true)                               // powrót do podglądu bez pytania
        #expect(service.saved.folders[0].previewOnly)
    }

    /// Alert SwiftUI zamyka się (i woła `cancelExecution`) zanim wystartuje `Task` z przycisku „Wyłącz podgląd”.
    /// Potwierdzenie musi więc działać na id przekazanym z widoku, a nie na polu, które zamknięcie już wyzerowało.
    @Test func confirmingStillWorksWhenTheAlertDismissalClearedThePendingFolderFirst() async {
        let folder = WatchedFolder(path: "/tmp/a", previewOnly: true, rules: [rule("R")])
        let (model, service) = model([folder])
        await model.requestPreviewOnly(folder.id, false)
        model.cancelExecution()                                                       // zamknięcie alertu
        await model.confirmExecution(folder.id)                                       // Task z przycisku
        #expect(service.saved.folders[0].previewOnly == false)
    }

    @Test func cancellingTheConfirmationKeepsThePreview() async {
        let folder = WatchedFolder(path: "/tmp/a", previewOnly: true)
        let (model, service) = model([folder])
        await model.requestPreviewOnly(folder.id, false)
        model.cancelExecution()
        #expect(model.pendingExecutionFolder == nil && service.saved.folders[0].previewOnly)
    }

    // MARK: reguły

    @Test func rulesCanBeAddedUpdatedDeletedAndDuplicated() async throws {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        let first = rule("Pierwsza")
        await model.saveRule(first, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["Pierwsza"])
        var edited = first; edited.name = "Zmieniona"
        await model.saveRule(edited, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["Zmieniona"])                 // ten sam id: podmiana, nie dubel
        await model.duplicateRule(first.id, in: folder.id)
        let rules = service.saved.folders[0].rules
        #expect(rules.map(\.name) == ["Zmieniona", "Zmieniona (kopia)"] && Set(rules.map(\.id)).count == 2)
        #expect(rules[1].enabled == false)                                                   // kopia startuje wyłączona
        await model.deleteRule(first.id, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["Zmieniona (kopia)"])
    }

    @Test func rulesAreReorderedWithTheirOrderPreserved() async {
        let rules = [rule("A"), rule("B"), rule("C")]
        let folder = WatchedFolder(path: "/tmp/a", rules: rules)
        let (model, service) = model([folder])
        await model.moveRule(from: 2, to: 0, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["C", "A", "B"])
        await model.moveRule(from: 0, to: 99, in: folder.id)                                  // poza zakresem: na koniec
        #expect(service.saved.folders[0].rules.map(\.name) == ["A", "B", "C"])
        await model.moveRule(from: 7, to: 1, in: folder.id)                                   // nieistniejący indeks: nic
        #expect(service.saved.folders[0].rules.map(\.name) == ["A", "B", "C"])
    }

    @Test func aBlockedRuleCannotBeEnabledAndSaysWhy() async {
        var blocked = rule("Zablokowana", enabled: false)
        blocked.blockedReasons = ["nieznany warunek"]
        let folder = WatchedFolder(path: "/tmp/a", rules: [blocked, rule("Zwykła", enabled: false)])
        let (model, service) = model([folder])
        await model.setRuleEnabled(blocked.id, true, in: folder.id)
        #expect(service.saved.folders[0].rules[0].enabled == false && model.saveError?.contains("nieznany warunek") == true)
        await model.setRuleEnabled(folder.rules[1].id, true, in: folder.id)
        #expect(service.saved.folders[0].rules[1].enabled)
    }

    @Test func aRuleCanBeCopiedToAnotherFolder() async {
        let source = WatchedFolder(path: "/tmp/a", rules: [rule("R")])
        let target = WatchedFolder(path: "/tmp/b")
        let (model, service) = model([source, target])
        await model.copyRule(source.rules[0].id, from: source.id, to: target.id)
        #expect(service.saved.folders[0].rules.count == 1 && service.saved.folders[1].rules.map(\.name) == ["R"])
        #expect(service.saved.folders[1].rules[0].id != source.rules[0].id)                  // świeży identyfikator
    }

    @Test func importedRulesAreAppendedOnceAndOnlyIdenticalDefinitionsAreSkipped() async {
        let existing = rule("Istniejąca")
        let folder = WatchedFolder(path: "/tmp/a", rules: [existing])
        let (model, service) = model([folder])
        var sameNameOtherContent = rule("Istniejąca"); sameNameOtherContent.actions = [.trash]
        let added = await model.importRules([existing, sameNameOtherContent, rule("Nowa 1"), rule("Nowa 2")], into: folder.id)
        // ta sama nazwa, inna treść = osobna reguła (nazwy nie są kluczami); identyczna treść = pominięta
        #expect(added == 3 && service.saved.folders[0].rules.map(\.name) == ["Istniejąca", "Istniejąca", "Nowa 1", "Nowa 2"])
        #expect(await model.importRules([rule("Nowa 1")], into: folder.id) == 0 && service.saves == 1)
        #expect(await model.importRules([rule("X")], into: UUID()) == 0)
    }

    @Test func rulesMoveUpAndDownAndStopAtTheEnds() async {
        let a = rule("A"), b = rule("B"), c = rule("C")
        let folder = WatchedFolder(path: "/tmp/a", rules: [a, b, c])
        let (model, service) = model([folder])
        await model.moveRule(c.id, by: -1, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["A", "C", "B"])
        await model.moveRule(a.id, by: 1, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["C", "A", "B"])
        let saves = service.saves
        await model.moveRule(c.id, by: -1, in: folder.id)                                   // już na górze: nic się nie dzieje
        await model.moveRule(b.id, by: 1, in: folder.id)                                    // już na dole
        #expect(service.saves == saves)
    }

    @Test func foldersCanBeGroupedAndGroupNamesKeepTheirFirstUseOrder() async {
        let f1 = WatchedFolder(path: "/tmp/a"), f2 = WatchedFolder(path: "/tmp/b"), f3 = WatchedFolder(path: "/tmp/c")
        let (model, service) = model([f1, f2, f3])
        await model.setFolderGroup(f2.id, " Rower ")
        await model.setFolderGroup(f3.id, "Kalendarz")
        await model.setFolderGroup(f1.id, "Rower")
        #expect(model.groupNames == ["Rower", "Kalendarz"] && service.saved.folders[1].group == "Rower")
        await model.setFolderGroup(f3.id, "   ")
        #expect(service.saved.folders[2].group == nil)
    }

    @Test func emptyGroupsCanBeCreatedRenamedReorderedAndDeleted() async {
        let f1 = WatchedFolder(path: "/tmp/a"), f2 = WatchedFolder(path: "/tmp/b")
        let (model, service) = model([f1, f2])
        let first = await model.addGroup("Rower"), second = await model.addGroup("Kalendarz")
        let duplicate = await model.addGroup("rower"), blank = await model.addGroup("  ")
        #expect(first && second && !duplicate && !blank)                                                  // duplikat (wielkość liter) i pusta nazwa odrzucone
        #expect(model.groupNames == ["Rower", "Kalendarz"] && service.saved.groups == ["Rower", "Kalendarz"])
        await model.setFolderGroup(f1.id, "rower")                                                        // pisownia istniejącej grupy wygrywa
        #expect(service.saved.folders[0].group == "Rower")
        await model.moveGroup("Kalendarz", by: -1)
        #expect(model.groupNames == ["Kalendarz", "Rower"])
        await model.renameGroup("Rower", to: "Rower PL")
        #expect(service.saved.folders[0].group == "Rower PL" && model.groupNames == ["Kalendarz", "Rower PL"])
        await model.deleteGroup("Rower PL")
        #expect(service.saved.folders[0].group == nil && model.groupNames == ["Kalendarz"])
    }

    // MARK: zapis i błędy

    @Test func aFailedSaveRevertsTheModelAndShowsTheError() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        service.saveFailure = "dysk pełny"
        await model.setFolderEnabled(folder.id, false)
        #expect(model.set.folders[0].enabled && model.saveError?.contains("dysk pełny") == true)   // model wraca do stanu z dysku
    }

    @Test func aBrokenFileBlocksEverySaveAndExplainsItself() async {
        let (model, service) = model([WatchedFolder(path: "/tmp/a")], loadError: "błąd w linii 3")
        #expect(model.loadError == "błąd w linii 3")
        await model.addFolder(path: "/tmp/b")
        #expect(service.saves == 0 && model.saveError?.contains("błąd w linii 3") == true)
    }

    @Test func aSuccessfulSaveClearsThePreviousError() async {
        let (model, _) = model()
        await model.addFolder(path: "wzgledna")
        #expect(model.saveError != nil)
        await model.addFolder(path: "/tmp/ok")
        #expect(model.saveError == nil)
    }

    @Test func statusesAreRefreshedFromTheService() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        service.statuses = [folder.id: .unavailable("dysk niezamontowany: X")]
        await model.refreshStatuses()
        #expect(model.statusText(for: folder.id) == "dysk niezamontowany: X")
        service.statuses = [folder.id: .watching]
        await model.refreshStatuses()
        #expect(model.statusText(for: folder.id) == nil)
    }

    @Test func titlesCountRulesAndFlagTheOnesThatNeedAttention() {
        var blocked = rule("B", enabled: false); blocked.blockedReasons = ["x"]
        let folder = WatchedFolder(path: "/tmp/a", rules: [rule("A"), rule("C", enabled: false), blocked])
        let (model, _) = model([folder])
        #expect(model.summary(of: folder) == "3 reguł: aktywnych 1, wyłączonych 2, wymaga uwagi 1")
    }

    // MARK: szeregowanie zapisów (recenzja: dwa szybkie zapisy nie mogą się nadpisać)

    private actor Gate {
        private var open = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async { if open { return }; await withCheckedContinuation { waiters.append($0) } }
        func release() { open = true; waiters.forEach { $0.resume() }; waiters = [] }
    }

    @Test func twoOverlappingChangesBothSurvive() async {
        let folder = WatchedFolder(path: "/tmp/a", rules: [rule("R")])
        let (model, service) = model([folder])
        let gate = Gate()
        service.saveGate = { await gate.wait() }
        // pierwszy zapis wisi na bramce, drugi startuje w międzyczasie
        async let first: Void = model.setRuleEnabled(folder.rules[0].id, false, in: folder.id)
        async let second: Void = model.setFolderEnabled(folder.id, false)
        try? await Task.sleep(for: .milliseconds(50))
        await gate.release()
        _ = await (first, second)
        let saved = service.saved.folders[0]
        #expect(saved.rules[0].enabled == false && saved.enabled == false)             // obie zmiany w pliku
        #expect(model.set == service.saved)                                              // i w modelu
    }

    @Test func twoQuickDepthIncrementsAddUp() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        let gate = Gate()
        service.saveGate = { await gate.wait() }
        async let a: Void = model.setRecursionDepth(folder.id, (model.folder(folder.id)?.recursionDepth ?? 0) + 1)
        async let b: Void = model.setFolderEnabled(folder.id, false)
        try? await Task.sleep(for: .milliseconds(50))
        await gate.release()
        _ = await (a, b)
        #expect(service.saved.folders[0].recursionDepth == 1 && service.saved.folders[0].enabled == false)
    }

    @Test func aChangeMadeOutsideTheProgramIsLoadedAndTheSaveRefusesInsteadOfOverwritingIt() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        var edited = folder; edited.rules = [rule("Dopisana ręcznie")]
        service.changeOnDisk(FileRuleSet(folders: [edited]))
        await model.setFolderEnabled(folder.id, false)
        #expect(model.set.folders[0].rules.map(\.name) == ["Dopisana ręcznie"])         // wczytano zmianę z dysku
        #expect(service.saved.folders[0].enabled && model.saveError?.contains("zmienił się") == true)   // nic nie nadpisano
        await model.setFolderEnabled(folder.id, false)                                     // powtórzenie już działa
        #expect(service.saved.folders[0].enabled == false && service.saved.folders[0].rules.count == 1)
    }

    // MARK: edytor w modelu

    @Test func unsavedEditorChangesBlockNavigationUntilDecided() async {
        let folder = WatchedFolder(path: "/tmp/a", rules: [rule("A"), rule("B")])
        let (model, _) = model([folder])
        model.select(.rule(folder: folder.id, rule: folder.rules[0].id))
        #expect(model.editor != nil && !model.hasUnsavedChanges)
        model.editor?.setName("Zmieniona")
        model.select(.rule(folder: folder.id, rule: folder.rules[1].id))
        #expect(model.pendingRoute != nil && model.route == .rule(folder: folder.id, rule: folder.rules[0].id))   // zostaje, czeka na decyzję
        model.keepEditing()
        #expect(model.pendingRoute == nil && model.editor?.draft.name == "Zmieniona")
        model.select(.history)
        model.discardAndContinue()
        #expect(model.route == .history && model.editor == nil)
    }

    @Test func savingTheEditorStoresTheRuleAndClearsTheUnsavedState() async {
        let folder = WatchedFolder(path: "/tmp/a", rules: [rule("A")])
        let (model, service) = model([folder])
        model.select(.rule(folder: folder.id, rule: folder.rules[0].id))
        model.editor?.setName("Nowa nazwa")
        #expect(model.hasUnsavedChanges)
        #expect(await model.saveEditor())
        #expect(service.saved.folders[0].rules[0].name == "Nowa nazwa" && !model.hasUnsavedChanges)
        model.select(.folder(folder.id))                                                   // bez pytania: wszystko zapisane
        #expect(model.route == .folder(folder.id))
    }

    @Test func aNewRuleCanBeCreatedThroughTheEditor() async {
        let folder = WatchedFolder(path: "/tmp/a")
        let (model, service) = model([folder])
        model.select(.rule(folder: folder.id, rule: UUID()))
        model.editor?.setName("Nowa")
        model.editor?.addAction(kindID: "trash")
        #expect(await model.saveEditor())
        #expect(service.saved.folders[0].rules.map(\.name) == ["Nowa"])
        if case .rule(_, let id) = model.route { #expect(id == service.saved.folders[0].rules[0].id) } else { Issue.record("trasa powinna wskazywać zapisaną regułę") }
    }

    // MARK: kopiowanie i import (recenzja bezpieczeństwa)

    @Test func copiesAreDisabledAndKeepTheirName() async {
        let source = WatchedFolder(path: "/tmp/a", rules: [rule("R")])
        let target = WatchedFolder(path: "/tmp/b", rules: [rule("R")])
        let (model, service) = model([source, target])
        await model.copyRule(source.rules[0].id, from: source.id, to: target.id)
        let copied = service.saved.folders[1].rules
        #expect(copied.map(\.name) == ["R", "R"] && copied[1].enabled == false)
    }

    @Test func importedRulesKeepTheirEnabledStateOnlyInAPreviewFolder() async {
        let live = WatchedFolder(path: "/tmp/a", previewOnly: false)
        let preview = WatchedFolder(path: "/tmp/b", previewOnly: true)
        let (model, service) = model([live, preview])
        await model.importRules([rule("Z skryptem"), rule("Z skryptem")], into: live.id)
        #expect(service.saved.folders[0].rules.count == 1 && service.saved.folders[0].rules[0].enabled == false)   // także duplikat w samym imporcie odpada
        await model.importRules([rule("W podglądzie")], into: preview.id)
        #expect(service.saved.folders[1].rules[0].enabled)                                                           // w podglądzie: stan z Hazela zachowany
        await model.importRules([rule("Wyłączona w Hazelu", enabled: false)], into: preview.id)
        #expect(service.saved.folders[1].rules.last?.enabled == false)
    }
}

@MainActor @Suite struct RuleDragAndConditionInsertTests {
    @Test func draggingARuleOntoAnotherTakesItsPlace() async {
        let a = FileRule(name: "A", actions: [.trash]), b = FileRule(name: "B", actions: [.trash]), c = FileRule(name: "C", actions: [.trash])
        let folder = WatchedFolder(path: "/tmp/a", rules: [a, b, c])
        let service = FakeFileRules(FileRuleSet(folders: [folder]))
        let model = FileRulesModel(service: service)
        await model.moveRule(c.id, onto: a.id, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["C", "A", "B"])
        await model.moveRule(c.id, onto: b.id, in: folder.id)
        #expect(service.saved.folders[0].rules.map(\.name) == ["A", "B", "C"])
        let saves = service.saves
        await model.moveRule(a.id, onto: a.id, in: folder.id)                                     // na samą siebie: nic
        await model.moveRule(UUID(), onto: a.id, in: folder.id)
        #expect(service.saves == saves)
    }

    @Test func aRowPlusInsertsAConditionDirectlyBelowAtTheSameLevel() {
        let editor = FileRuleEditorModel(rule: FileRule(name: "R", conditions: .group(.all, [
            .group(.any, [.leaf(Condition(.name, .contains, .text("a")))]), .leaf(Condition(.fileExtension, .equals, .text("ics"))),
        ]), actions: [.trash]), existingNames: [], folderPath: "/tmp", recursionDepth: 0)
        editor.insertCondition(after: [0, 0])                                                     // pod „Nazwa” w grupie wewnętrznej
        guard case .group(_, let root) = editor.draft.conditions, case .group(_, let inner) = root[0] else { Issue.record("zła struktura"); return }
        #expect(inner.count == 2 && root.count == 2)
        #expect(root[1] == .leaf(Condition(.fileExtension, .equals, .text("ics"))))               // „ics” zostaje na zewnątrz, pod grupą
        editor.insertCondition(after: [0])                                                        // pod całą grupą wewnętrzną, na poziomie korzenia
        guard case .group(_, let after) = editor.draft.conditions else { return }
        #expect(after.count == 3 && after[2] == .leaf(Condition(.fileExtension, .equals, .text("ics"))))
        editor.insertGroup(after: [2])
        guard case .group(_, let last) = editor.draft.conditions else { return }
        #expect(last.count == 4 && last[3] == .group(.all, []))
    }
}

@MainActor @Suite struct FolderDisplayNameTests {
    @Test func listsShowTheLastPathComponentAndDisambiguateOnlyOnClashes() {
        let a = WatchedFolder(path: "/Users/x/Library/CloudStorage/Chmura/Kalendarz"), b = WatchedFolder(path: "/Users/x/Downloads/DMGs")
        let c = WatchedFolder(path: "/Users/x/Rower/Activities"), d = WatchedFolder(path: "/Users/y/Documents/Activities")
        let model = FileRulesModel(service: FakeFileRules(FileRuleSet(folders: [a, b, c, d])))
        #expect(model.displayName(of: a) == "Kalendarz" && model.displayName(of: b) == "DMGs")
        #expect(model.displayName(of: c) == "Activities (Rower)" && model.displayName(of: d) == "Activities (Documents)")
    }
}
