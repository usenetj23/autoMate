import Foundation
import Testing
@testable import AutoMateFiles

@Suite struct FileRuleTests {
    @Test func theUsersHazelRulesAreExpressibleAndValid() {
        for rule in [HazelSamples.moveToTrash, HazelSamples.newlyAdded, HazelSamples.installTag, HazelSamples.screenshots,
                     HazelSamples.textFiles, HazelSamples.sort] {
            #expect(rule.problems.isEmpty, "\(rule.name): \(rule.problems)")
        }
        #expect(HazelSamples.newlyAdded.continueMatching && !HazelSamples.moveToTrash.continueMatching)
    }

    @Test func aRuleNeedsANameAndAtLeastOneAction() {
        #expect(!FileRule(name: "  ", actions: [.trash]).problems.isEmpty)
        #expect(!FileRule(name: "Pusta", actions: []).problems.isEmpty)
    }

    @Test func conditionAndActionProblemsAreAttributedToTheRule() {
        let bad = FileRule(
            name: "Zła",
            conditions: .leaf(Condition(.name, .matchesRegex, .text("("))),
            actions: [.move(destination: FilePattern("względna"), conflict: .number), .addTags([])])
        #expect(bad.problems.count == 3)
        #expect(bad.problems.allSatisfy { $0.contains("Zła") })
    }

    @Test func aBlockedRuleOnlyReportsItsBlockAndIsNeverValid() {
        let blocked = FileRule(name: "Z nowszej wersji", actions: [.trash], blockedReasons: ["nieznana akcja „upload”"])
        #expect(blocked.isBlocked)
        #expect(blocked.problems == ["Reguła zablokowana: nieznana akcja „upload”"])
    }

    @Test func actionValidationCoversEveryKind() {
        #expect(FileAction.trash.problem == nil)
        #expect(FileAction.setColorLabel(ColorLabel(7)).problem == nil)
        #expect(FileAction.setColorLabel(ColorLabel(8)).problem != nil)
        #expect(FileAction.setColorLabel(ColorLabel(-1)).problem != nil)
        #expect(FileAction.addTags(["a", "b c"]).problem == nil)
        #expect(FileAction.addTags(["a,b"]).problem != nil)
        #expect(FileAction.removeTags(["x\ny"]).problem != nil)
        #expect(FileAction.removeTags([" "]).problem != nil)
        #expect(FileAction.unarchive(destination: nil).problem == nil)
        #expect(FileAction.unarchive(destination: FilePattern("rel")).problem != nil)
        #expect(FileAction.open(.defaultApp).problem == nil)
        #expect(FileAction.open(.bundleIdentifier("com.apple.Preview")).problem == nil)
        #expect(FileAction.open(.bundleIdentifier(" ")).problem != nil)
        #expect(FileAction.rename(pattern: FilePattern("a/b"), conflict: .number).problem != nil)
        #expect(Set([FileAction.trash, .move(destination: FilePattern("/x"), conflict: .number), .copy(destination: FilePattern("/x"), conflict: .skip),
                     .rename(pattern: FilePattern("x"), conflict: .number), .setColorLabel(ColorLabel(1)), .addTags(["a"]),
                     .removeTags(["a"]), .unarchive(destination: nil), .open(.defaultApp)].map(\.kindName)).count == 9)
    }
}

@Suite struct WatchedFolderTests {
    @Test func aNewFolderStartsInPreviewMode() {
        #expect(WatchedFolder(path: "/Users/x/Downloads").previewOnly)
    }

    @Test func folderPathAndDepthAreValidated() {
        #expect(WatchedFolder(path: "/Users/x/Downloads").problems.isEmpty)
        #expect(WatchedFolder(path: "~/Downloads").problems.isEmpty)
        #expect(!WatchedFolder(path: "Downloads").problems.isEmpty)
        #expect(!WatchedFolder(path: "/").problems.isEmpty)                       // katalog główny: nigdy
        #expect(!WatchedFolder(path: "/Users/x", recursionDepth: 9).problems.isEmpty)
        #expect(!WatchedFolder(path: "/Users/x", recursionDepth: -1).problems.isEmpty)
    }

    @Test func duplicateRuleIdsAreReportedAndRuleProblemsBubbleUp() {
        let rule = HazelSamples.sort
        let folder = WatchedFolder(path: "/Users/x", rules: [rule, rule])
        #expect(folder.problems.contains { $0.contains("powtórzony identyfikator") })
        let broken = WatchedFolder(path: "/Users/x", rules: [FileRule(name: "", actions: [])])
        #expect(broken.problems.count == 2)
    }

    @Test func theSameFolderTwiceIsReportedCaseInsensitively() {
        let set = FileRuleSet(folders: [WatchedFolder(path: "/Users/x/Downloads"), WatchedFolder(path: "/users/x/downloads/")])
        #expect(set.problems.contains { $0.contains("więcej niż raz") })
        #expect(FileRuleSet(folders: [WatchedFolder(path: "/a"), WatchedFolder(path: "/b")]).problems.isEmpty)
    }

    @Test func theWholeSetSurvivesAJSONRoundTrip() throws {
        let set = FileRuleSet(folders: [WatchedFolder(path: "~/Downloads", recursionDepth: 2, previewOnly: false, rules: [
            HazelSamples.moveToTrash, HazelSamples.installTag, HazelSamples.textFiles,
            FileRule(name: "Daty", conditions: .group(.any, [
                .leaf(Condition(.dateModified, .isBefore, .date(Date(timeIntervalSince1970: 1_700_000_000)))),
                .group(.none, [.leaf(Condition(.size, .greaterThan, .number(1 << 40)))]),
            ]), actions: [.open(.bundleIdentifier("com.apple.Preview")), .unarchive(destination: nil)], note: "notatka"),
        ])])
        let data = try JSONEncoder().encode(set)
        #expect(try JSONDecoder().decode(FileRuleSet.self, from: data) == set)
    }
}

@Suite struct ImportFixNoteTests {
    private let note = "Import z Hazela. Notatka z Hazela: ważne. WYMAGA POPRAWKI (wyłączona, bramka „nigdy”): AppleScript pod Hazela"
    private func rule(gate: Bool) -> FileRule {
        FileRule(name: "R", enabled: false, conditions: .group(.all, (gate ? [ConditionNode.group(.any, [])] : []) + [.leaf(Condition(.fileExtension, .equals, .text("ics")))]),
                 actions: [.trash], note: note)
    }

    @Test func theFixInfoIsShownOnlyWhileTheGateIsStillThere() {
        #expect(rule(gate: true).needsImportFix && rule(gate: true).cleanedNote == note)           // z bramką: notatka bez zmian
        #expect(!rule(gate: false).needsImportFix)
        #expect(rule(gate: false).cleanedNote == "Import z Hazela. Notatka z Hazela: ważne.")        // bez bramki: tylko to, co nadal prawdziwe
        var onlyFix = rule(gate: false); onlyFix.note = "WYMAGA POPRAWKI (x)"
        #expect(onlyFix.cleanedNote == nil)
        var plain = rule(gate: false); plain.note = "Zwykła notatka"
        #expect(plain.cleanedNote == "Zwykła notatka" && !plain.needsImportFix)
    }
}
