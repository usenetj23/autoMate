import AutoMateFiles
import Foundation
import Testing

@testable import AutoMateHazelImport

// MARK: - Budowniczowie drzewa archiwum (tak, jak widzi je dekoder)

private func obj(_ name: String, _ fields: [String: ArchiveValue] = [:]) -> ArchiveValue { .object(className: name, fields: fields) }
private func keyPath(_ key: String) -> ArchiveValue {
    obj("NSKeyPathExpression", ["NSArguments": .array([obj("NSKeyPathSpecifierExpression", ["NSKeyPath": .string(key)])])])
}
private func constant(_ value: ArchiveValue) -> ArchiveValue { obj("NSConstantValueExpression", ["NSConstantValue": value]) }
private func custom(_ selector: String) -> ArchiveValue { obj("NSCustomPredicateOperator", ["NSSelectorName": .string(selector), "NSOperatorType": .int(11)]) }
private func standard(_ type: Int64) -> ArchiveValue { obj("NSComparisonPredicateOperator", ["NSOperatorType": .int(type), "NSModifier": .int(2)]) }
private func compare(_ left: String, _ op: ArchiveValue, _ right: ArchiveValue) -> ArchiveValue {
    obj("NSComparisonPredicate", ["NSLeftExpression": keyPath(left), "NSPredicateOperator": op, "NSRightExpression": right])
}
private func extensionIs(_ text: String) -> ArchiveValue { compare("displayExtensions", standard(4), constant(.string(text))) }
private func decimal(_ amount: UInt16, exponent: Int64 = 0, className: String = "NSDecimalNumber") -> ArchiveValue {
    var mantissa = [UInt8](repeating: 0, count: 16)
    mantissa[0] = UInt8(amount & 0xFF); mantissa[1] = UInt8(amount >> 8)
    return obj(className, ["NS.mantissa": .data(Data(mantissa)), "NS.exponent": .int(exponent), "NS.negative": .bool(false), "NS.length": .int(1)])
}
private func measurement(_ amount: ArchiveValue, _ unit: String) -> ArchiveValue {
    obj("NoodleMeasurement", ["amount": amount, "unit": obj("NoodleUnit", ["name": .string(unit), "dimension": .string("time")])])
}
private func moveTo(_ path: String, options: [String: ArchiveValue] = [:]) -> ArchiveValue {
    obj("HazelMoveAction", ["parameter": obj("HazelConcreteFolder", ["path": .string(path)]), "options": .dictionary(options)])
}
private let toTrash = obj("HazelMoveAction", ["parameter": obj("HazelTrashFolder"), "options": .dictionary([:])])
private let continueAction = obj("HazelContinueAction", ["parameter": .null])
private func rule(_ name: String, type: Int64 = 1, _ criteria: [ArchiveValue], _ actions: [ArchiveValue], note: ArchiveValue = .null) -> ArchiveValue {
    obj("HazelRule", ["description": .string(name), "predicateType": .int(type), "criteria": .array(criteria), "actions": .array(actions), "note": note])
}
private func translate(_ rules: [ArchiveValue]) throws -> HazelImportResult {
    try HazelTranslator(appBundleID: { $0 == "/Applications/IINA.app" ? "com.colliderli.iina" : nil })
        .translate(obj("HazelRuleSet", ["rules": .array(rules), "version": .int(27)]))
}
private func single(_ rule: ArchiveValue) throws -> (FileRule, [HazelImportNote]) {
    let result = try translate([rule])
    return (result.rules[0], result.notes)
}

// MARK: - Warunki

@Suite struct HazelConditionTests {
    @Test func extensionNameAndKindConditionsMapToOurAttributes() throws {
        let (r, _) = try single(rule("R", [
            extensionIs("gpx"),
            compare("displayBasename", custom("hazelContainsObject:"), constant(.string("screenshot"))),
            compare("displayName", standard(4), constant(.string("DMGs"))),
            compare("typeObject", custom("isType:"), constant(.string("hazelkind:Disk Image"))),
            compare("typeObject", custom("isType:"), constant(.string("public.image"))),
        ], [toTrash]))
        #expect(r.conditions == .group(.all, [
            .leaf(Condition(.fileExtension, .equals, .text("gpx"))),
            .leaf(Condition(.name, .contains, .text("screenshot"))),
            .leaf(Condition(.fileName, .equals, .text("DMGs"))),
            .leaf(Condition(.kind, .conformsTo, .text("public.disk-image"))),
            .leaf(Condition(.kind, .conformsTo, .text("public.image"))),
        ]))
        #expect(r.enabled)
    }

    @Test func aSingleConditionIsNotWrappedInAGroupAndTheTruePredicateMeansAlways() throws {
        #expect(try single(rule("R", [extensionIs("md")], [toTrash])).0.conditions == .leaf(Condition(.fileExtension, .equals, .text("md"))))
        #expect(try single(rule("R", [obj("NSTruePredicate")], [toTrash])).0.conditions == .always)
        #expect(try single(rule("R", [], [toTrash])).0.conditions == .always)
    }

    @Test func notEqualAndNotCompoundBecomeNegationAndNoneGroups() throws {
        let (r, _) = try single(rule("R", [
            compare("displayName", standard(5), constant(.string("Temp Folder"))),
            obj("NSCompoundPredicate", ["NSCompoundPredicateType": .int(0), "NSSubpredicates": .array([compare("typeObject", custom("isType:"), constant(.string("public.folder")))])]),
        ], [toTrash]))
        #expect(r.conditions == .group(.all, [
            .leaf(Condition(.fileName, .equals, .text("Temp Folder"), negated: true)),
            .group(.none, [.leaf(Condition(.kind, .conformsTo, .text("public.folder")))]),
        ]))
    }

    @Test func thePredicateTypeChoosesAllAnyOrNone() throws {
        let criteria = [extensionIs("a"), extensionIs("b")]
        #expect(try single(rule("R", type: 1, criteria, [toTrash])).0.conditions.groupMode == .all)
        #expect(try single(rule("R", type: 2, criteria, [toTrash])).0.conditions.groupMode == .any)
        #expect(try single(rule("R", type: 0, criteria, [toTrash])).0.conditions.groupMode == GroupMode.none)
    }

    @Test func ageConditionsReadTheDecimalMeasurement() throws {
        let inLast = { (amount: ArchiveValue, unit: String) in compare("dateAdded", custom("hazelIsInTheLast:"), constant(measurement(amount, unit))) }
        #expect(try single(rule("R", [inLast(decimal(7), "Day")], [toTrash])).0.conditions == .leaf(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 7, unit: .day)))))
        #expect(try single(rule("R", [inLast(decimal(2), "Week")], [toTrash])).0.conditions == .leaf(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 2, unit: .week)))))
        #expect(try single(rule("R", [inLast(decimal(3, exponent: 1), "Month")], [toTrash])).0.conditions == .leaf(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 30, unit: .month)))))
        let created = compare("dateCreated", custom("hazelIsInTheLast:"), constant(measurement(decimal(1), "Year")))
        #expect(try single(rule("R", [created], [toTrash])).0.conditions == .leaf(Condition(.dateCreated, .inLast, .duration(RelativeDuration(amount: 1, unit: .year)))))
    }

    @Test func theClassNameUsedByRealHazelFilesIsUnderstoodToo() throws {
        // regresja: w prawdziwych plikach liczba to `NSDecimalNumberPlaceholder`; test na ręcznych drzewach tego nie wykrył
        let age = compare("dateAdded", custom("hazelIsInTheLast:"), constant(measurement(decimal(7, className: "NSDecimalNumberPlaceholder"), "Day")))
        let (r, notes) = try single(rule("R", [age], [toTrash]))
        #expect(r.enabled && notes.isEmpty)
        #expect(r.conditions == .leaf(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 7, unit: .day)))))
    }

    @Test func anAgeThatIsNotAPositiveWholeNumberOrHasAnUnknownUnitBlocksTheRule() throws {
        let bad = [decimal(0), decimal(5, exponent: -1)]
        for amount in bad {
            let (r, notes) = try single(rule("R", [compare("dateAdded", custom("hazelIsInTheLast:"), constant(measurement(amount, "Day")))], [toTrash]))
            #expect(!r.enabled && notes.contains { $0.severity == .blocking })
        }
        let (r, _) = try single(rule("R", [compare("dateAdded", custom("hazelIsInTheLast:"), constant(measurement(decimal(1), "Fortnight")))], [toTrash]))
        #expect(!r.enabled)
    }

    @Test func dateAddedComparedWithDateMatchedOrTodayMapsToTheNewFileConditions() throws {
        let afterMatched = compare("dateAdded", standard(2), obj("NSKeyPathExpression", ["NSArguments": .array([obj("NSKeyPathSpecifierExpression", ["NSKeyPath": .string("dateMatched")])])]))
        let today = compare("dateAdded", standard(4), obj("NSKeyPathExpression", ["NSArguments": .array([obj("NSKeyPathSpecifierExpression", ["NSKeyPath": .string("today")])])]))
        #expect(try single(rule("R", [afterMatched], [toTrash])).0.conditions == .leaf(Condition(.dateAdded, .isAfterLastMatched)))
        #expect(try single(rule("R", [today], [toTrash])).0.conditions == .leaf(Condition(.dateAdded, .isToday)))
    }

    @Test func tagsAndLabelColors() throws {
        let (r, notes) = try single(rule("R", [
            compare("tags", custom("hazelContainsObjectThatContainsObject:"), constant(.string("Blue"))),
            compare("tags", custom("hazelContainsObjects:"), constant(.array([.string("archive")]))),
            compare("labelColor", standard(4), constant(.int(5))),
        ], [toTrash]))
        #expect(r.conditions == .group(.all, [
            .leaf(Condition(.tags, .contains, .text("Blue"))), .leaf(Condition(.tags, .contains, .text("archive"))), .leaf(Condition(.colorLabel, .equals, .number(5))),
        ]))
        #expect(r.enabled && notes.allSatisfy { $0.severity == .info })               // dopasowanie całego tagu to tylko uwaga
    }

    @Test func unknownConditionsBlockTheRuleInsteadOfBeingGuessed() throws {
        let cases: [ArchiveValue] = [
            compare("dateMatched", custom("hazelDidChange:"), constant(obj("NSNull"))),
            compare("typeObject", custom("isType:"), constant(.string("hazelkind:Nieznany rodzaj"))),
            compare("sizeBytes", standard(4), constant(.int(1))),
            obj("NSSomethingPredicate"),
        ]
        for criterion in cases {
            let (r, notes) = try single(rule("R", [extensionIs("pdf"), criterion], [toTrash]))
            #expect(!r.enabled && notes.contains { $0.severity == .blocking })
        }
    }
}

// MARK: - Akcje

@Suite struct HazelActionTests {
    @Test func moveCopyAndTrashKeepThePathAndNeverReplace() throws {
        let (r, notes) = try single(rule("R", [extensionIs("a")], [
            moveTo("~/Downloads/zips"), toTrash,
            obj("HazelCopyAction", ["parameter": obj("HazelConcreteFolder", ["path": .string("~/Kopie")]), "options": .dictionary([:])]),
        ]))
        #expect(r.actions == [.move(destination: FilePattern("~/Downloads/zips"), conflict: .number), .trash, .copy(destination: FilePattern("~/Kopie"), conflict: .number)])
        #expect(r.enabled && notes.isEmpty)
    }

    @Test func discardingDuplicatesAndReplacingAreImportedAsSafeOptions() throws {
        let (r, notes) = try single(rule("R", [extensionIs("pdf")], [moveTo("~/PDF", options: ["throwAwayDupes": .bool(true), "replaceExisting": .int(1)])]))
        // „zastąp” odkłada stary plik do Kosza (nie nadpisuje w miejscu), „duplikat” wyrzuca nowy plik do Kosza
        #expect(r.enabled && r.actions == [.move(destination: FilePattern("~/PDF"), conflict: .replace, options: PlacementOptions(throwAwayDuplicate: true))])
        #expect(notes.isEmpty)
    }

    @Test func labelTagsAndUnarchive() throws {
        let (r, _) = try single(rule("R", [extensionIs("a")], [
            obj("HazelLabelAction", ["parameter": .int(5)]),
            obj("HazelAddTagsAction", ["parameter": .array([.string("wallpaper")])]),
            obj("HazelRemoveTagsAction", ["parameter": .array([.string("Blue")])]),
            obj("HazelUnarchiveAction", ["parameter": .null]),
        ]))
        #expect(r.actions == [.setColorLabel(ColorLabel(5)), .addTags(["wallpaper"]), .removeTags(["Blue"]), .unarchive(destination: nil)])
    }

    @Test func continueBecomesTheRuleFlagNotAnAction() throws {
        let (r, notes) = try single(rule("R", [extensionIs("a")], [obj("HazelLabelAction", ["parameter": .int(2)]), continueAction]))
        #expect(r.continueMatching && r.actions == [.setColorLabel(ColorLabel(2))] && notes.isEmpty)
        #expect(try single(rule("R", [extensionIs("a")], [toTrash])).0.continueMatching == false)
    }

    @Test func renameTokensBecomeAPattern() throws {
        let tokens: [ArchiveValue] = [
            obj("HazelFilenameFormatToken", ["name": .string("name")]), .string("-"), obj("HazelCounterFormatToken", ["name": .string("counter")]),
            .string("."), obj("HazelFilenameFormatToken", ["name": .string("extension")]),
        ]
        let (r, notes) = try single(rule("R", [extensionIs("a")], [obj("HazelRenameAction", ["parameter": .array(tokens)])]))
        #expect(r.actions == [.rename(pattern: FilePattern("{name}-{counter}.{extension}"), conflict: .number)])
        #expect(notes.isEmpty)
        let dated: [ArchiveValue] = [obj("HazelFilenameFormatToken", ["name": .string("dateAdded")]), .string(" "), obj("HazelFilenameFormatToken", ["name": .string("name")])]
        let (d, dateNotes) = try single(rule("R", [extensionIs("a")], [obj("HazelRenameAction", ["parameter": .array(dated)])]))
        #expect(d.actions == [.rename(pattern: FilePattern("{added.year}-{added.month}-{added.day} {name}"), conflict: .number)])
        #expect(d.enabled && dateNotes.count == 1 && dateNotes[0].severity == .info)
    }

    @Test func openResolvesTheBundleIdentifierOrBlocks() throws {
        let known = obj("HazelAppData", ["alias": obj("NoodleFileAlias", ["path": .string("/Applications/IINA.app")])])
        #expect(try single(rule("R", [extensionIs("a")], [obj("HazelOpenAction", ["parameter": known])])).0.actions == [.open(.bundleIdentifier("com.colliderli.iina"), bringToFront: false)])
        #expect(try single(rule("R", [extensionIs("a")], [obj("HazelOpenAction", ["parameter": obj("HazelDefaultAppData")])])).0.actions == [.open(.defaultApp, bringToFront: false)])
        let missing = obj("HazelAppData", ["alias": obj("NoodleFileAlias", ["path": .string("/Applications/Nie ma.app")])])
        #expect(!(try single(rule("R", [extensionIs("a")], [obj("HazelOpenAction", ["parameter": missing])])).0.enabled))
    }

    @Test func importIntoPhotosKeepsTheAlbumAndAddsAnInfoNote() throws {
        let photos = obj("HazelPhotosAction", ["parameter": obj("NoodleMediaContainerSpecifier", ["name": .string("Imported"), "type": .int(1)])])
        let (r, notes) = try single(rule("Import into Photos", [extensionIs("jpg")], [photos]))
        #expect(r.enabled && r.actions == [.importToPhotos(album: "Imported")])
        #expect(notes.count == 1 && notes[0].severity == .info && notes[0].message.contains("oryginał zostaje"))
    }

    @Test func createFolderBecomesSortingIntoASubfolder() throws {
        let tokens: [ArchiveValue] = [obj("HazelFilenameFormatToken", ["name": .string("extension")])]
        let (r, notes) = try single(rule("Sort", [obj("NSTruePredicate")], [obj("HazelCreateFolderAction", ["parameter": .array(tokens)])]))
        #expect(r.enabled && notes.isEmpty && r.actions == [.sortIntoSubfolder(FilePattern("{extension}"))])
    }

    @Test func shortcutsAndShellScriptsAreTranslated() throws {
        let shortcut = obj("HazelShortcutAction", ["parameter": obj("HazelShortcutsEventsShortcut", ["name": .string("Convert To JPEG")])])
        let inline = obj("HazelShellScriptAction", ["parameter": obj("HazelShellScript", ["shell": .string("/bin/zsh"), "script": .data(Data("echo \"$1\"".utf8))])])
        let file = obj("HazelShellScriptAction", ["parameter": obj("NoodleFileAlias", ["path": .string("/Users/ja/bin/hazel-run.sh")])])
        let (r, notes) = try single(rule("R", [extensionIs("fit")], [shortcut, inline, file]))
        #expect(r.enabled && notes.isEmpty)
        #expect(r.actions == [
            .runShortcut(name: "Convert To JPEG"),
            .runScript(ScriptAction(language: .shell, shell: "/bin/zsh", body: .inline("echo \"$1\""))),
            .runScript(ScriptAction(language: .shell, body: .file("/Users/ja/bin/hazel-run.sh"))),
        ])
    }

    @Test func anAppleScriptWrittenForHazelIsKeptAsTextButBlocksTheRule() throws {
        let hazelStyle = "on hazelProcessFile(theFile, inputAttributes)\n tell application \"Calendar\" to activate\nend hazelProcessFile"
        let plain = "on run argv\n return item 1 of argv\nend run"
        let action = obj("HazelAppleScriptAction", ["parameter": obj("HazelOSAScript", ["data": .data(Data([9, 9]))])])
        let translate = { (source: String) throws -> (FileRule, [HazelImportNote]) in
            let result = try HazelTranslator(decompile: { _ in source }).translate(obj("HazelRuleSet", ["rules": .array([rule("R", [extensionIs("ics")], [action])])]))
            return (result.rules[0], result.notes)
        }
        let (blocked, blockedNotes) = try translate(hazelStyle)
        #expect(!blocked.enabled && blockedNotes.contains { $0.severity == .blocking && $0.message.contains("hazelProcessFile") })
        #expect(blocked.actions == [.runScript(ScriptAction(language: .appleScript, body: .inline(hazelStyle)))])    // tekst zachowany
        let (ok, okNotes) = try translate(plain)
        #expect(ok.enabled && okNotes.isEmpty)
    }

    @Test func actionsWeCannotDoYetBlockTheRuleAndNameTheReason() throws {
        let unsupported: [(ArchiveValue, String)] = [
            (obj("HazelShellScriptAction", ["parameter": obj("HazelShellScript", ["shell": .string("/usr/bin/evil"), "script": .data(Data("echo".utf8))])]), "skrypt powłoki"),
            (obj("HazelAppleScriptAction", ["parameter": obj("HazelOSAScript", ["data": .data(Data([1, 2, 3]))])]), "AppleScript"),
            (obj("HazelPhotosAction", ["parameter": .null]), "Zdjęć"),
            (obj("HazelCreateFolderAction", ["parameter": .array([obj("HazelFilenameFormatToken", ["name": .string("dateCreated")])])]), "podfolder"),
            (obj("HazelNiczegoNieZnamAction"), "nieznana akcja"),
            (obj("HazelMoveAction", ["parameter": .null, "options": .dictionary([:])]), "cel nie jest folderem"),
        ]
        for (action, reason) in unsupported {
            let (r, notes) = try single(rule("R", [extensionIs("heic")], [action]))
            #expect(!r.enabled, "\(reason)")
            #expect(notes.contains { $0.severity == .blocking && $0.message.contains(reason) }, "\(reason)")
        }
    }
}

// MARK: - Bezpieczeństwo reguły zablokowanej

@Suite struct HazelSafetyTests {
    @Test func protectedDestinationsAreBlockedButCloudDrivesAreNot() throws {
        let home = NSHomeDirectory()
        for raw in ["~/Library/LaunchAgents", home + "/Library/Preferences", "~/.ssh", "~/Documents/.hidden", "/etc/hosts.d", "/usr/local/bin", "/Library/Foo"] {
            let (r, notes) = try single(rule("R", [extensionIs("plist")], [moveTo(raw)]))
            #expect(!r.enabled && notes.contains { $0.severity == .blocking && $0.message.contains("chronionym") }, "\(raw)")
        }
        for raw in ["~/Library/CloudStorage/OneDrive-Osobisty/Inbox", "~/Library/Mobile Documents/com~apple~CloudDocs/X", "~/Downloads/zips", "/Volumes/NAS/Archiwum"] {
            let (r, _) = try single(rule("R", [extensionIs("pdf")], [moveTo(raw)]))
            #expect(r.enabled, "\(raw)")
        }
    }

    @Test func maliciousNumbersCannotTrapTheDecimalReader() {
        let bad: [ArchiveValue] = [
            obj("NSDecimalNumber", ["NS.mantissa": .data(Data(repeating: 1, count: 16)), "NS.exponent": .int(0), "NS.negative": .bool(false), "NS.length": .int(-1)]),
            obj("NSDecimalNumber", ["NS.mantissa": .data(Data(repeating: 1, count: 16)), "NS.exponent": .int(Int64.min), "NS.negative": .bool(false), "NS.length": .int(1)]),
            obj("NSDecimalNumber", ["NS.mantissa": .data(Data(repeating: 1, count: 16)), "NS.exponent": .int(Int64.max), "NS.negative": .bool(false), "NS.length": .int(1)]),
        ]
        for number in bad { #expect(HazelTranslator.integer(number) == nil) }
    }

    @Test func tooDeepConditionTreesAreBlockedInsteadOfExpanded() throws {
        var node = compare("displayName", standard(4), constant(.string("x")))
        for _ in 0..<20 { node = obj("NSCompoundPredicate", ["NSCompoundPredicateType": .int(1), "NSSubpredicates": .array([node])]) }
        let (r, notes) = try single(rule("R", [node], [toTrash]))
        #expect(!r.enabled && notes.contains { $0.message.contains("zagnieżdżone") })
    }

    @Test func aHugeFileIsRejectedBeforeParsing() {
        #expect(throws: KeyedArchiveError.tooLarge) { try HazelRules.parse(Data(count: HazelRules.maxFileBytes + 1)) }
    }
}

@Suite struct HazelDecompilerTests {
    @Test func garbageIsNeverTreatedAsAScript() {
        #expect(OSADecompiler.source(of: Data([1, 2, 3])) == nil)
        #expect(OSADecompiler.source(of: Data()) == nil)
        #expect(OSADecompiler.source(of: Data("on run\nend run".utf8)) == nil)         // zwykły tekst to nie skompilowany skrypt
    }

    @Test func aCompiledScriptIsReadBackAsText() throws {
        // skompilowany w locie przez OSAKit: sprawdza całą drogę kompilacja -> bajty -> tekst
        let source = "on run argv\n return \"ok\"\nend run"
        let compiled = try compile(source)
        #expect(compiled.starts(with: Data("FasdUAS".utf8)))
        #expect(OSADecompiler.source(of: compiled)?.contains("return \"ok\"") == true)
    }

    private func compile(_ source: String) throws -> Data {
        try compileWithOSA(source)
    }
}

@Suite struct HazelBlockedRuleTests {
    @Test func aBlockedRuleIsDisabledGatedByANeverConditionAndStillSavable() throws {
        let (r, _) = try single(rule("Convert HEIC", [extensionIs("heic")], [obj("HazelCreateFolderAction", ["parameter": .array([obj("HazelFilenameFormatToken", ["name": .string("dateCreated")])])]), moveTo("~/pics")]))
        #expect(!r.enabled)
        guard case .group(.all, let parts) = r.conditions, parts.first == .group(.any, []) else { Issue.record("brak bramki „nigdy”"); return }
        #expect(parts.count == 2 && parts[1] == .leaf(Condition(.fileExtension, .equals, .text("heic"))))    // oryginał zachowany pod bramką
        #expect(r.actions == [.move(destination: FilePattern("~/pics"), conflict: .number)])               // tłumaczalne akcje zostają
        #expect(r.note?.contains("WYMAGA POPRAWKI") == true)
        #expect(FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [r])]).savingProblems.isEmpty)
    }

    @Test func aRuleWithNoTranslatableActionGetsAPlaceholderSoItCanBeSaved() throws {
        let folder = obj("HazelCreateFolderAction", ["parameter": .array([obj("HazelFilenameFormatToken", ["name": .string("dateCreated")])])])
        let (r, _) = try single(rule("Sort", [extensionIs("jpg")], [folder]))
        #expect(!r.enabled && r.actions == [.addTags([HazelTranslator.placeholderTag])])
        #expect(FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [r])]).savingProblems.isEmpty)
    }

    @Test func theGateReallyNeverMatches() throws {
        let folder = obj("HazelCreateFolderAction", ["parameter": .array([obj("HazelFilenameFormatToken", ["name": .string("dateCreated")])])])
        let (r, _) = try single(rule("R", [obj("NSTruePredicate")], [folder]))
        let snapshot = FileSnapshot(path: "/tmp/a.jpg", dateAdded: Date())
        #expect(ConditionEvaluator().matches(r.conditions, for: snapshot, context: EvaluationContext(now: Date())) == false)
    }

    @Test func namesAreTrimmedAndEmptyOnesGetADefault() throws {
        let result = try translate([rule("  Sort  ", [extensionIs("a")], [toTrash]), rule("", [extensionIs("a")], [toTrash])])
        #expect(result.rules.map(\.name) == ["Sort", "Reguła bez nazwy"])
        #expect(Set(result.rules.map(\.id)).count == 2)                                   // świeże identyfikatory
    }

    @Test func aHazelNoteIsKept() throws {
        let (r, _) = try single(rule("R", [extensionIs("a")], [toTrash], note: .string("moja uwaga")))
        #expect(r.note?.contains("moja uwaga") == true)
    }

    @Test func nonRuleSetsAreRejected() {
        #expect(throws: HazelImportError.notAHazelRuleSet) { try HazelTranslator().translate(.object(className: "Coś", fields: [:])) }
    }
}

// MARK: - Prawdziwe pliki

@Suite(.enabled(if: hasHazelFixtures)) struct HazelRealFilesTests {
    @Test func theNumberOfRulesInTheSampleExportsMatchesAndNothingThrows() throws {
        var total = 0
        for file in RealExportDecodingTests.fixtures {
            let result = try HazelRules.parse(try Data(contentsOf: file))
            total += result.rules.count
            for rule in result.rules where !rule.enabled { #expect(rule.conditions != .always, "\(file.lastPathComponent): \(rule.name)") }
        }
        #expect(total == 34)
    }

    @Test func theDMGSampleBecomesAWorkingRule() throws {
        let file = try #require(RealExportDecodingTests.fixtures.first { $0.lastPathComponent == "Downloads.hazelrules" })
        let result = try HazelRules.parse(try Data(contentsOf: file), translator: HazelTranslator(appBundleID: { _ in nil }))
        let dmg = try #require(result.rules.first { $0.name == "DMG Files" })
        #expect(dmg.enabled)
        #expect(dmg.conditions == .group(.all, [
            .leaf(Condition(.kind, .conformsTo, .text("public.disk-image"))), .leaf(Condition(.dateAdded, .isAfterLastMatched)),
        ]))
        #expect(dmg.actions == [.move(destination: FilePattern("~/Downloads/DMGs"), conflict: .number)])
        let convert = try #require(result.rules.first { $0.name == "Convert HEIC" })
        #expect(convert.enabled)                                                           // Skrót, a potem oryginał do Kosza
        #expect(convert.actions == [.runShortcut(name: "Convert To JPEG"), .trash])
    }

    @Test func theHZLRHeaderIsSkipped() throws {
        let file = try #require(RealExportDecodingTests.fixtures.first { $0.lastPathComponent == "DMGs.hazelrules" })
        let plain = try Data(contentsOf: file)
        let wrapped = Data("HZLR".utf8) + Data([0, 0, 0, 0x1B]) + Data(repeating: 0xAB, count: 32) + plain
        #expect(try HazelRules.parse(wrapped).rules.map(\.name) == HazelRules.parse(plain).rules.map(\.name))
    }

    /// Prawdziwe reguły użytkownika (tylko do odczytu, nic nie jest kopiowane do projektu); pomijane, gdy Hazela nie ma.
    @Test func theLiveHazelRulesTranslateAndEveryBlockedRuleIsInert() throws {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hazel")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".hazelrules") }
        guard !files.isEmpty else { return }
        for name in files {
            let result = try HazelRules.parse(try Data(contentsOf: directory.appendingPathComponent(name)), translator: HazelTranslator(appBundleID: { _ in nil }))
            for rule in result.rules where !rule.enabled {
                guard case .group(.all, let parts) = rule.conditions, parts.first == .group(.any, []) else {
                    Issue.record("wyłączona reguła „\(rule.name)” bez bramki „nigdy”"); continue
                }
            }
            #expect(!result.notes.contains { $0.message.contains("niezrozumiały okres") }, "\(name): warunki wieku muszą się czytać")
            let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: result.rules)])
            #expect(set.savingProblems.isEmpty, "\(name): \(set.savingProblems)")
        }
    }
}

private extension ConditionNode {
    var groupMode: GroupMode? {
        if case .group(let mode, _) = self { return mode }
        return nil
    }
}

import OSAKit

private func compileWithOSA(_ source: String) throws -> Data {
    let script = OSAScript(source: source)
    var error: NSDictionary?
    guard script.compileAndReturnError(&error) else { throw NSError(domain: "osa", code: 1) }
    guard let data = script.compiledData(forType: "scpt", using: [], error: &error) else { throw NSError(domain: "osa", code: 2) }
    return data
}


@Suite struct HazelLocalSettingsTests {
    @Test func enabledStateAndFolderOptionsAreReadFromTheLocalRulesDb() {
        let archive = ArchiveValue.dictionary([
            "rules": .dictionary(["AAA": .dictionary(["active": .bool(false)]), "BBB": .dictionary(["active": .int(1)])]),
            "options": .dictionary(["PurgeDupes": .bool(true), "PurgePartialDownloads": .bool(false)]),
            "rulesFile": .dictionary(["path": .string("/Users/x/apps settings/hazel/Downloads.hazelrules")]),
        ])
        let s = HazelLocalSettings.parse(archive: archive)
        #expect(s.active == ["AAA": false, "BBB": true] && s.purgeDuplicates == true && s.purgePartialDownloads == false && s.rulesFileName == "Downloads")
    }

    @Test func importAppliesTheHazelActiveFlagButNeverEnablesABlockedRule() throws {
        func hazelRule(_ name: String, id: String, criteria: [ArchiveValue]) -> ArchiveValue {
            obj("HazelRule", ["description": .string(name), "identifier": .string(id), "predicateType": .int(1), "criteria": .array(criteria),
                              "actions": .array([toTrash])])
        }
        let result = try HazelTranslator().translate(obj("HazelRuleSet", ["rules": .array([
            hazelRule("Włączona", id: "ID-1", criteria: [extensionIs("a")]), hazelRule("Wyłączona", id: "ID-2", criteria: [extensionIs("b")]),
            hazelRule("Zablokowana", id: "ID-3", criteria: [compare("nieznanyKlucz", standard(4), constant(.string("x")))]),
        ])]))
        #expect(result.hazelIDs.count == 3 && result.needsAttention == 1)
        let applied = result.applying(active: ["ID-1": true, "ID-2": false, "ID-3": true])
        #expect(applied.rules.map(\.enabled) == [true, false, false])                              // zablokowana nigdy nie zostaje włączona
        #expect(applied.needsAttention == 1)                                                        // wyłączona w Hazelu to nie „do poprawki”
        #expect(result.applying(active: [:]).rules.map(\.enabled) == [true, true, false])          // brak wpisu = włączona (domyślne w Hazelu)
    }
}
