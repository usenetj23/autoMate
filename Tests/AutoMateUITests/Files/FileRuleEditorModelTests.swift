import AutoMateFiles
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct FileRuleEditorModelTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func editor(_ rule: FileRule? = nil, names: Set<String> = [], folder: String = "/tmp/in", depth: Int = 0) -> FileRuleEditorModel {
        FileRuleEditorModel(rule: rule, existingNames: names, folderPath: folder, recursionDepth: depth, now: { self.now })
    }
    private func leaf(_ model: FileRuleEditorModel, _ path: [Int]) -> Condition? {
        if case .leaf(let condition)? = model.node(at: path) { return condition }
        return nil
    }

    // MARK: nowa reguła

    @Test func aNewRuleStartsEmptyInvalidAndUnchanged() {
        let model = editor()
        #expect(model.draft.conditions == .group(.all, []))
        #expect(model.draft.actions.isEmpty && model.draft.name.isEmpty)
        #expect(!model.hasChanges && !model.canSave && model.isNew)
        #expect(model.errors.contains { $0.contains("nazwę") } && model.errors.contains { $0.contains("akcji") })
    }

    @Test func anEditedRuleKeepsItsIdentityAndTracksChanges() {
        let rule = FileRule(name: "R", conditions: .leaf(Condition(.name, .contains, .text("a"))), actions: [.trash])
        let model = editor(rule)
        #expect(!model.isNew && !model.hasChanges && model.result().id == rule.id)
        #expect(model.draft.conditions == .group(.all, [.leaf(Condition(.name, .contains, .text("a")))]))   // korzeń zawsze jest grupą
        model.setName("Nowa")
        #expect(model.hasChanges)
        model.setName("R")
        #expect(!model.hasChanges)                                                                           // powrót do oryginału
    }

    @Test func markSavedMakesTheDraftTheNewBaseline() {
        let model = editor(FileRule(name: "R", conditions: .always, actions: [.trash]))
        model.setName("Inna")
        #expect(model.hasChanges)
        model.markSaved()
        #expect(!model.hasChanges)
        model.setName("R")
        #expect(model.hasChanges)                                                         // porównanie z nowym stanem, nie ze starym
    }

    // MARK: warunki

    @Test func conditionsAreAddedWithValidDefaultsForTheirSchema() {
        let model = editor()
        model.addCondition(at: [])
        #expect(leaf(model, [0]) == Condition(.name, .contains, .text("")))
        #expect(model.node(at: [0]) != nil && model.node(at: [1]) == nil)
    }

    @Test func changingTheAttributeResetsTheOperatorAndValueToValidOnes() {
        let model = editor()
        model.addCondition(at: [])
        model.setAttribute(at: [0], .dateAdded)
        #expect(leaf(model, [0])?.attribute == .dateAdded && leaf(model, [0])?.op == .inLast)
        #expect(leaf(model, [0])?.value == .duration(RelativeDuration(amount: 7, unit: .day)))
        model.setAttribute(at: [0], .colorLabel)
        #expect(leaf(model, [0])?.op == .equals && leaf(model, [0])?.value == .number(0))
        model.setAttribute(at: [0], .size)
        #expect(leaf(model, [0])?.op == .equals && leaf(model, [0])?.value == .number(1_048_576))
        model.setAttribute(at: [0], .isLocked)
        #expect(leaf(model, [0])?.op == .isTrue && leaf(model, [0])?.value == ConditionValue.none)
    }

    @Test func negationSurvivesAnAttributeChange() {
        let model = editor()
        model.addCondition(at: [])
        model.setNegated(at: [0], true)
        model.setAttribute(at: [0], .tags)
        #expect(leaf(model, [0])?.negated == true && leaf(model, [0])?.op == .contains)
    }

    @Test func changingTheOperatorKeepsTheValueWhenItsKindMatchesAndResetsItOtherwise() {
        let model = editor()
        model.addCondition(at: [])
        model.setText(at: [0], "abc")
        model.setOperator(at: [0], .beginsWith)
        #expect(leaf(model, [0])?.value == .text("abc"))
        model.setAttribute(at: [0], .dateAdded)
        model.setOperator(at: [0], .isToday)
        #expect(leaf(model, [0])?.value == ConditionValue.none)
        model.setOperator(at: [0], .inLast)
        #expect(leaf(model, [0])?.value == .duration(RelativeDuration(amount: 7, unit: .day)))
        model.setOperator(at: [0], .isBefore)
        #expect(leaf(model, [0])?.value == .date(now))
    }

    @Test func offeredOperatorsComeFromTheSchema() {
        let model = editor()
        model.addCondition(at: [])
        #expect(model.operators(at: [0]).map(\.op) == RuleSchema.operators(for: .name).map(\.op))
        model.setAttribute(at: [0], .isLocked)
        #expect(model.operators(at: [0]).map(\.op) == [.isTrue])
    }

    @Test func valuesAreEditedPerKind() {
        let model = editor()
        model.addCondition(at: [])
        model.setAttribute(at: [0], .dateAdded)
        model.setDuration(at: [0], amount: 3, unit: .week)
        #expect(leaf(model, [0])?.value == .duration(RelativeDuration(amount: 3, unit: .week)))
        model.setDuration(at: [0], amount: 0, unit: .week)                          // poza zakresem: przycięte do najmniejszej dozwolonej
        #expect(leaf(model, [0])?.value == .duration(RelativeDuration(amount: 1, unit: .week)))
        model.setAttribute(at: [0], .size)
        model.setNumber(at: [0], 5_000)
        #expect(leaf(model, [0])?.value == .number(5_000))
        model.setNumber(at: [0], -4)
        #expect(leaf(model, [0])?.value == .number(0))
    }

    @Test func groupsNestAndChangeMode() {
        let model = editor()
        model.addGroup(at: [])
        model.addCondition(at: [0])
        model.setGroupMode(at: [0], .any)
        #expect(model.node(at: [0]) == .group(.any, [.leaf(Condition(.name, .contains, .text("")))]))
        #expect(leaf(model, [0, 0]) != nil)
        model.setGroupMode(at: [], .none)
        if case .group(let mode, _) = model.draft.conditions { #expect(mode == .none) }
    }

    @Test func nodesAreRemovedButTheRootIsNot() {
        let model = editor()
        model.addCondition(at: []); model.addCondition(at: [])
        model.setText(at: [1], "druga")
        model.removeNode(at: [0])
        #expect(leaf(model, [0])?.value == .text("druga") && model.node(at: [1]) == nil)
        model.removeNode(at: [])                                                    // korzenia nie ma jak usunąć
        #expect(model.node(at: []) != nil)
        model.removeNode(at: [5, 1])                                                // zła ścieżka: nic
        #expect(model.node(at: [0]) != nil)
    }

    @Test func nestingDepthIsLimited() {
        let model = editor()
        var path: [Int] = []
        for _ in 0..<12 { model.addGroup(at: path); path.append(0) }
        #expect(model.draft.conditions.depth <= ConditionNode.maxDepth)
    }

    // MARK: akcje

    @Test func actionsAreAddedByKindEditedReorderedAndRemoved() {
        let model = editor()
        for kind in ["move", "rename", "trash", "color", "add_tags", "shortcut", "script"] { model.addAction(kindID: kind) }
        #expect(model.draft.actions.map(\.kindName) == ["move", "rename", "trash", "setColorLabel", "addTags", "runShortcut", "runScript"])
        model.replaceAction(at: 0, .move(destination: FilePattern("~/Archiwum/{year}"), conflict: .skip))
        model.moveAction(from: 2, to: 0)
        #expect(model.draft.actions.map(\.kindName).prefix(2) == ["trash", "move"])
        model.removeAction(at: 0)
        #expect(model.draft.actions.first == .move(destination: FilePattern("~/Archiwum/{year}"), conflict: .skip))
        model.moveAction(from: 99, to: 0); model.removeAction(at: 99)               // złe indeksy: nic
        #expect(model.draft.actions.count == 6)
    }

    @Test func everyActionKindHasATitleAndAStartingPoint() {
        for kind in FileRuleEditorModel.actionKinds {
            let model = editor()
            model.addAction(kindID: kind.id)
            #expect(model.draft.actions.count == 1, "\(kind.id)")
            #expect(!kind.title.isEmpty)
        }
        let model = editor()
        model.addAction(kindID: "nie-ma")
        #expect(model.draft.actions.isEmpty)
    }

    // MARK: walidacja i zapis

    @Test func aValidRuleCanBeSavedAndTheResultIsTheDraft() {
        let model = editor()
        model.setName("Faktury")
        model.addCondition(at: [])
        model.setText(at: [0], "faktura")
        model.addAction(kindID: "trash")
        #expect(model.errors.isEmpty && model.canSave)
        let rule = model.result()
        #expect(rule.name == "Faktury" && rule.actions == [.trash] && rule.enabled)
    }

    @Test func ruleNamesMayRepeatInAFolderLikeInHazel() {
        let model = editor(names: ["Faktury"])
        model.setName("Faktury")
        model.addAction(kindID: "trash")
        #expect(model.canSave)
    }

    @Test func schemaProblemsInValuesAreReported() {
        let model = editor()
        model.setName("R"); model.addAction(kindID: "trash")
        model.addCondition(at: [])
        model.setOperator(at: [0], .matchesRegex)
        model.setText(at: [0], "([")                                              // niepoprawny regex
        #expect(!model.errors.isEmpty && !model.canSave)
        model.setText(at: [0], "^a.*")
        #expect(model.errors.isEmpty)
    }

    @Test func aDestinationInsideAWatchedFolderWithDepthWarnsAboutALoop() {
        let model = editor(folder: "/tmp/in", depth: 2)
        model.setName("R")
        model.addAction(kindID: "move")
        model.replaceAction(at: 0, .move(destination: FilePattern("/tmp/in/sub"), conflict: .number))
        #expect(model.warnings.contains { $0.contains("pętl") })
        model.replaceAction(at: 0, .move(destination: FilePattern("/tmp/inny"), conflict: .number))
        #expect(model.warnings.isEmpty)
        let shallow = editor(folder: "/tmp/in", depth: 0)
        shallow.addAction(kindID: "move")
        shallow.replaceAction(at: 0, .move(destination: FilePattern("/tmp/in/sub"), conflict: .number))
        #expect(shallow.warnings.isEmpty)                                          // podfolder nie jest obserwowany
    }

    // MARK: reguły zablokowane i bramka z importu

    @Test func aBlockedRuleIsReadOnly() {
        var blocked = FileRule(name: "Zablokowana", enabled: false, conditions: .group(.all, []), actions: [.trash], blockedReasons: ["nieznany warunek"])
        blocked.blockedRaw = "name: x"
        let model = editor(blocked)
        #expect(model.isReadOnly)
        model.setName("Zmiana"); model.addAction(kindID: "trash"); model.addCondition(at: [])
        #expect(model.draft == blocked && !model.hasChanges && !model.canSave)
    }

    @Test func theNeverGateFromTheImportIsRecognisedAndCanBeRemoved() {
        let gated = FileRule(
            name: "Z importu", enabled: false,
            conditions: .group(.all, [.group(.any, []), .leaf(Condition(.fileExtension, .equals, .text("heic")))]), actions: [.trash])
        let model = editor(gated)
        #expect(model.hasNeverGate)
        model.removeNeverGate()
        #expect(!model.hasNeverGate && model.draft.conditions == .group(.all, [.leaf(Condition(.fileExtension, .equals, .text("heic")))]))
        #expect(model.hasChanges)
    }

    @Test func aUserWrittenEmptyAnyGroupElsewhereIsNotTreatedAsTheGate() {
        let model = editor(FileRule(name: "R", conditions: .group(.all, [.leaf(Condition(.name, .contains, .text("a"))), .group(.any, [])]), actions: [.trash]))
        #expect(!model.hasNeverGate)                                               // bramka to dokładnie pierwszy warunek korzenia
    }
}

@Suite struct FileRuleTitlesTests {
    @Test func everyCaseHasAUniqueNonEmptyTitle() {
        #expect(Set(FileAttribute.allCases.map(FileRuleTitles.attribute)).count == FileAttribute.allCases.count)
        #expect(Set(ConditionOperator.allCases.map(FileRuleTitles.op)).count == ConditionOperator.allCases.count)
        #expect(Set(RelativeUnit.allCases.map(FileRuleTitles.unit)).count == RelativeUnit.allCases.count)
        #expect(Set(GroupMode.allCases.map(FileRuleTitles.group)).count == 3)
        #expect(Set(ScriptLanguage.allCases.map(FileRuleTitles.language)).count == 3)
        #expect(Set(ConflictPolicy.allCases.map(FileRuleTitles.conflict)).count == ConflictPolicy.allCases.count)
        #expect(Set((0...7).map(FileRuleTitles.colorLabel)).count == 8 && FileRuleTitles.colorLabel(99) == "Pomarańczowy")
    }

    @Test func everyOperatorOfTheSchemaIsOfferedWithATitle() {
        for attribute in FileAttribute.allCases {
            for spec in RuleSchema.operators(for: attribute) { #expect(!FileRuleTitles.op(spec.op).isEmpty) }
        }
    }
}

@MainActor @Suite struct NeverGateNoteTests {
    @Test func removingTheGateCleansTheStaleFixNoteAndSavingNeverWritesItBack() {
        let gated = FileRule(name: "R", enabled: false, conditions: .group(.all, [.group(.any, []), .leaf(Condition(.fileExtension, .equals, .text("ics")))]),
                             actions: [.trash], note: "Import z Hazela. WYMAGA POPRAWKI (wyłączona, bramka „nigdy”): x")
        let editor = FileRuleEditorModel(rule: gated, existingNames: [], folderPath: "/tmp", recursionDepth: 0)
        #expect(editor.hasNeverGate && editor.displayNote?.contains("WYMAGA POPRAWKI") == true)
        editor.removeNeverGate()
        #expect(!editor.hasNeverGate && editor.displayNote == "Import z Hazela." && editor.result().note == "Import z Hazela.")
        // reguła zapisana wcześniej ze starą notatką, ale już bez bramki: formularz jej nie pokazuje, zapis ją czyści
        var stale = gated; stale.conditions = .group(.all, [.leaf(Condition(.fileExtension, .equals, .text("ics")))])
        let reopened = FileRuleEditorModel(rule: stale, existingNames: [], folderPath: "/tmp", recursionDepth: 0)
        #expect(reopened.displayNote == "Import z Hazela." && reopened.result().note == "Import z Hazela.")
    }
}
