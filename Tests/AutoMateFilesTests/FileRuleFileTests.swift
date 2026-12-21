import Foundation
import Testing
import Yams
@testable import AutoMateFiles

private func sampleSet() -> FileRuleSet {
    FileRuleSet(folders: [
        WatchedFolder(path: "~/Downloads", recursionDepth: 2, previewOnly: false, rules: [
            HazelSamples.newlyAdded, HazelSamples.installTag, HazelSamples.screenshots, HazelSamples.textFiles,
            HazelSamples.moveToTrash, HazelSamples.sort,
            FileRule(name: "Wszystkie rodzaje wartości", conditions: .group(.all, [
                .leaf(Condition(.fileName, .matchesRegex, .text("^IMG_\\d+\\.(jpg|heic)$"))),
                .group(.any, [
                    .leaf(Condition(.size, .greaterThan, .number(5 * 1024 * 1024 * 1024))),
                    .group(.none, [.leaf(Condition(.colorLabel, .equals, .number(5)))]),
                ]),
                .leaf(Condition(.dateModified, .isBefore, .date(Date(timeIntervalSince1970: 1_700_000_000)))),
                .leaf(Condition(.dateLastMatched, .isEmpty)),
                .leaf(Condition(.comment, .isEmpty, negated: true)),
                .leaf(Condition(.isLocked, .isTrue, negated: true)),
            ]), actions: [
                .copy(destination: FilePattern("/Volumes/Kopie/{now.year}"), conflict: .skip),
                .removeTags(["stare"]), .unarchive(destination: nil), .unarchive(destination: FilePattern("~/Rozpakowane")),
                .open(.defaultApp), .open(.bundleIdentifier("com.apple.Preview")), .setColorLabel(ColorLabel(0)),
            ], continueMatching: true, note: "Notatka z \"cudzysłowem\" i \\ ukośnikiem"),
        ]),
        WatchedFolder(path: "/Users/x/Desktop", enabled: false, rules: []),
    ])
}

@Suite struct FileRuleFileTests {
    @Test func roundTripPreservesEverythingAndEncodingIsDeterministic() throws {
        let set = sampleSet()
        let yaml = FileRuleFile.encode(set)
        let parsed = try FileRuleFile.parse(yaml: yaml)
        #expect(parsed == set)
        #expect(FileRuleFile.encode(parsed) == yaml)                         // drugi zapis identyczny: bez dryfu
        #expect(set.problems.isEmpty)
    }

    @Test func ruleOrderIsPriorityAndSurvivesTheFile() throws {
        let names = ["C", "A", "B"]
        let rules = names.map { FileRule(name: $0, actions: [.trash]) }
        let parsed = try FileRuleFile.parse(yaml: FileRuleFile.encode(FileRuleSet(folders: [WatchedFolder(path: "/a", rules: rules)])))
        #expect(parsed.folders[0].rules.map(\.name) == names)
    }

    @Test func emptyInputsGiveAnEmptySet() throws {
        #expect(try FileRuleFile.parse(yaml: "") == FileRuleSet())
        #expect(try FileRuleFile.parse(yaml: "  \n") == FileRuleSet())
        #expect(try FileRuleFile.parse(yaml: "version: 1\nfolders: []\n") == FileRuleSet())
        #expect(FileRuleFile.encode(FileRuleSet()) == "version: 1\nfolders: []\n")
    }

    @Test func specialCharactersInTextSurviveQuoting() throws {
        let tricky = ["on", "no", "12:30", "- x", "a\nb", "tab\there", "żółć 🎉", "\u{85}\u{2028}x", "# nie komentarz", "{a: b}", "null", "~"]
        let rule = FileRule(name: tricky[0], conditions: .group(.all, tricky.map { .leaf(Condition(.name, .contains, .text($0))) }),
                            actions: [.addTags(tricky.filter { !$0.contains("\n") && !$0.contains("\u{2028}") && !$0.contains("\u{85}") })],
                            note: tricky[4])
        let set = FileRuleSet(folders: [WatchedFolder(path: "/Users/x/\(tricky[6])", rules: [rule])])
        #expect(try FileRuleFile.parse(yaml: FileRuleFile.encode(set)) == set)
    }

    private func parseError(_ yaml: String) -> FileRuleFileError? {
        do { _ = try FileRuleFile.parse(yaml: yaml); return nil } catch { return error as? FileRuleFileError }
    }

    private let id1 = "11111111-1111-1111-1111-111111111111", id2 = "22222222-2222-2222-2222-222222222222"

    /// Plik z jednym folderem i jedną regułą; `rule` to wiersze reguły (po `name`), każdy wcięty tak, jak klucze reguły.
    private func file(folderExtra: String = "", rule: String) -> String {
        let ruleLines = rule.split(separator: "\n", omittingEmptySubsequences: false).map { "        " + $0.trimmingCharacters(in: .whitespaces) }
        let extra = folderExtra.isEmpty ? "" : "    \(folderExtra)\n"
        return "version: 1\nfolders:\n  - id: \(id1)\n    path: \"/tmp/x\"\n\(extra)    rules:\n      - id: \(id2)\n        name: \"R\"\n"
            + ruleLines.joined(separator: "\n") + "\n"
    }

    @Test func strictnessRejectsTyposAndWrongTypesWithAPath() {
        #expect(parseError("version: 2\nfolders: []")?.path == "version")
        #expect(parseError("folders: []")?.path == "version")
        #expect(parseError("version: 1\nfolder: []")?.message.contains("folder") == true)
        #expect(parseError("- a")?.message.contains("obiektu") == true)
        #expect(parseError("version: 1\nfolders: 5")?.path == "folders")
        #expect(parseError(file(folderExtra: "enabeld: true", rule: "actions: [{trash: {}}]"))?.path == "folders[0]")
        #expect(parseError(file(rule: "actoins: []"))?.path == "folders[0].rules[0]")
        #expect(parseError(file(rule: "actions: [{move: {to: \"/a\", conflcit: skip}}]"))?.path == "folders[0].rules[0].actions[0].move")
        #expect(parseError(file(rule: "actions: [{trash: {}, color: 1}]"))?.path == "folders[0].rules[0].actions[0]")
        #expect(parseError(file(rule: "match: {attribute: fileExtension, op: equals, value: 5}\nactions: [{trash: {}}]"))?.path == "folders[0].rules[0].match.value")
        #expect(parseError(file(rule: "match: {all: [], any: []}\nactions: [{trash: {}}]"))?.path == "folders[0].rules[0].match")
        #expect(parseError(file(rule: "match: {attribute: dateAdded, op: inLast, value: {amount: 1, unit: lata}}\nactions: [{trash: {}}]"))?.path == "folders[0].rules[0].match.value.unit")
        #expect(parseError(file(rule: "match: {attribute: dateModified, op: isBefore, value: \"wczoraj\"}\nactions: [{trash: {}}]"))?.path == "folders[0].rules[0].match.value")
        #expect(parseError(file(rule: "match: {attribute: isLocked, op: isTrue, value: true}\nactions: [{trash: {}}]"))?.path == "folders[0].rules[0].match.value")
        #expect(parseError(file(rule: "actions: [{open: Preview}]"))?.path == "folders[0].rules[0].actions[0].open")
    }

    @Test func identifiersAreRequiredAndUnique() {
        #expect(parseError("version: 1\nfolders:\n  - path: \"/a\"")?.path == "folders[0].id")
        #expect(parseError("version: 1\nfolders:\n  - id: nie-uuid\n    path: \"/a\"")?.path == "folders[0].id")
        let twin = "  - id: \(id1)\n    path: \"/a\"\n"
        #expect(parseError("version: 1\nfolders:\n\(twin)\(twin)")?.path == "folders[1].id")
        let rule = "      - id: \(id2)\n        name: \"R\"\n        actions: [{trash: {}}]\n"
        #expect(parseError("version: 1\nfolders:\n  - id: \(id1)\n    path: \"/a\"\n    rules:\n\(rule)\(rule)")?.path == "folders[0].rules[1].id")
    }

    @Test func defaultsApplyWhenKeysAreMissing() throws {
        let set = try FileRuleFile.parse(yaml: file(rule: "actions: [{trash: {}}]"))
        let folder = set.folders[0]
        #expect(folder.enabled && folder.previewOnly && folder.recursionDepth == 0)       // nowy folder: podgląd
        let rule = folder.rules[0]
        #expect(rule.enabled && !rule.continueMatching && rule.conditions == .always && rule.note == nil)
    }

    @Test func handWrittenYamlWithUnquotedOnOffKeysAndMissingOptionalPartsParses() throws {
        let yaml = """
        version: 1
        folders:
          - id: \(id1)
            path: "/tmp/x"
            enabled: on
            preview_only: off
            rules:
              - id: \(id2)
                name: "R"
                match: {attribute: tags, op: isEmpty, not: true}
                actions:
                  - unarchive:
                  - open: default
        """
        let rule = try FileRuleFile.parse(yaml: yaml).folders[0].rules[0]
        #expect(rule.actions == [.unarchive(destination: nil), .open(.defaultApp)])
        #expect(rule.conditions == .leaf(Condition(.tags, .isEmpty, negated: true)))
    }

    // MARK: Zgodność wprzód

    private let futureRule = [
        "      - id: 33333333-3333-3333-3333-333333333333",
        "        name: \"Z przyszłości\"",
        "        enabled: true",
        "        actions:",
        "          - teleport: {to: \"sftp://serwer/x\", user: \"a\"}",
        "        match: {all: [{attribute: cloudStatus, op: contains, value: \"faktura\"}]}",
    ].joined(separator: "\n")

    @Test func anUnknownActionOrAttributeBlocksOnlyThatRuleAndItComesBackUnchanged() throws {
        let yaml = "version: 1\nfolders:\n  - id: \(id1)\n    path: \"/tmp/x\"\n    rules:\n\(futureRule)\n"
            + "      - id: \(id2)\n        name: \"Znana\"\n        actions: [{trash: {}}]\n"
        let set = try FileRuleFile.parse(yaml: yaml)
        let rules = set.folders[0].rules
        #expect(rules.count == 2)
        #expect(rules[0].isBlocked && !rules[0].enabled && rules[0].blockedReasons.count == 2)
        #expect(rules[0].blockedReasons.contains { $0.contains("cloudStatus") } && rules[0].blockedReasons.contains { $0.contains("teleport") })
        #expect(!rules[1].isBlocked)
        #expect(set.savingProblems.isEmpty)                                   // blokada nie zatrzymuje zapisu pozostałych reguł
        #expect(set.problems.contains { $0.hasPrefix(FileRule.blockedPrefix) })

        // Zapis i ponowny odczyt: zablokowana reguła zachowuje całą treść (także część, której nie rozumiemy).
        let rewritten = FileRuleFile.encode(set)
        let again = try FileRuleFile.parse(yaml: rewritten)
        #expect(again == set)
        #expect(FileRuleFile.encode(again) == rewritten)
        let raw = try #require(again.folders[0].rules[0].blockedRaw)
        let dumped = try #require(try Yams.load(yaml: raw) as? [String: Any])
        let actions = try #require(dumped["actions"] as? [[String: Any]])
        #expect(actions.first?.keys.first == "teleport")
        #expect((dumped["match"] as? [String: Any])?.keys.first == "all")
        #expect(dumped["name"] as? String == "Z przyszłości")
    }

    @Test func eachKindOfUnknownPartBlocksTheRule() throws {
        let unknowns = [
            "match: {attribute: wymiary, op: equals, value: \"x\"}\nactions: [{trash: {}}]",
            "match: {attribute: name, op: wzbogacony, value: \"x\"}\nactions: [{trash: {}}]",
            "match: {attribute: isLocked, op: contains, value: \"x\"}\nactions: [{trash: {}}]",         // operator spoza schematu atrybutu
            "actions: [{move: {to: \"/a\", conflict: nadpisz}}]",
            "actions: [{zrob_cos: 1}]",
        ]
        for rule in unknowns {
            let parsed = try FileRuleFile.parse(yaml: file(rule: rule))
            #expect(parsed.folders[0].rules[0].isBlocked, "\(rule)")
        }
    }
}

@Suite struct FolderGroupCodecTests {
    @Test func theGroupRoundTripsAndEmptyGroupsAreDropped() throws {
        let set = FileRuleSet(folders: [
            WatchedFolder(path: "/tmp/a", group: "Rower: filmy"), WatchedFolder(path: "/tmp/b", group: "  "), WatchedFolder(path: "/tmp/c"),
        ], groups: ["Pusta", "Rower: filmy"])
        let again = try FileRuleFile.parse(yaml: FileRuleFile.encode(set))
        #expect(again.folders.map(\.group) == ["Rower: filmy", nil, nil])
        #expect(again.groups == ["Pusta", "Rower: filmy"] && again.allGroups == ["Pusta", "Rower: filmy"])
    }
}

@Suite struct PlacementCodecTests {
    @Test func conflictPoliciesAndOptionsRoundTripThroughYAML() throws {
        let actions: [FileAction] = [
            .move(destination: FilePattern("~/A"), conflict: .replace, options: PlacementOptions(throwAwayDuplicate: true, keepParentFolder: true)),
            .copy(destination: FilePattern("~/B"), conflict: .throwAway),
            .rename(pattern: FilePattern("{name}.{extension}"), conflict: .skip),
        ]
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: actions)])])
        let again = try FileRuleFile.parse(yaml: FileRuleFile.encode(set))
        #expect(again.folders[0].rules[0].actions == actions)
    }
}
