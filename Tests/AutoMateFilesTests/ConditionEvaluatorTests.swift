import Foundation
import Testing
@testable import AutoMateFiles

private let warsaw: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()

/// Piątek 2026-11-06, 12:00 w Warszawie.
private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    warsaw.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}
private let now = at(2026, 11, 6)
private let evaluator = ConditionEvaluator(calendar: warsaw)

private func check(_ node: ConditionNode, _ snapshot: FileSnapshot, lastMatched: Date? = nil) -> Bool {
    evaluator.matches(node, for: snapshot, context: EvaluationContext(now: now, dateLastMatched: lastMatched))
}
private func check(_ condition: Condition, _ snapshot: FileSnapshot, lastMatched: Date? = nil) -> Bool {
    check(.leaf(condition), snapshot, lastMatched: lastMatched)
}
private func days(_ n: Int) -> RelativeDuration { RelativeDuration(amount: n, unit: .day) }

@Suite struct TextConditionTests {
    private let file = FileSnapshot(path: "/Users/x/Downloads/Screenshot 2026-11-06 at 10.30.png")

    @Test func equalsContainsBeginsEndsIgnoreCase() {
        #expect(check(Condition(.name, .contains, .text("screenshot")), file))
        #expect(check(Condition(.name, .beginsWith, .text("SCREENSHOT 2026")), file))
        #expect(check(Condition(.name, .endsWith, .text("10.30")), file))
        #expect(!check(Condition(.name, .endsWith, .text(".png")), file))                    // `name` nie ma rozszerzenia
        #expect(check(Condition(.fileName, .endsWith, .text(".PNG")), file))
        #expect(check(Condition(.fileExtension, .equals, .text("PNG")), file))
        #expect(!check(Condition(.fileExtension, .equals, .text("jpg")), file))
    }

    @Test func nameEqualsAcceptsTheFullFileNameToo() {
        let report = FileSnapshot(path: "/x/raport.pdf")
        #expect(check(Condition(.name, .equals, .text("raport")), report))
        #expect(check(Condition(.name, .equals, .text("RAPORT.pdf")), report))               // wykluczenie „Name is not X.ext” działa
        #expect(check(Condition(.name, .equals, .text("raport.pdf"), negated: true), FileSnapshot(path: "/x/inny.pdf")))
        #expect(!check(Condition(.name, .equals, .text("raport.pdf"), negated: true), report))
        #expect(!check(Condition(.name, .contains, .text("pdf")), report))                    // `contains` tylko po nazwie bez rozszerzenia
        #expect(check(Condition(.fileName, .equals, .text("raport")), report) == false)
    }

    @Test func extensionMayBeTypedWithALeadingDot() {
        #expect(check(Condition(.fileExtension, .equals, .text(".pdf")), FileSnapshot(path: "/x/a.pdf")))
        #expect(!check(Condition(.fileExtension, .equals, .text("pdf")), FileSnapshot(path: "/x/Makefile")))
        // Pusta wartość jest odrzucana przez walidację schematu, ale sam ewaluator porównuje po prostu z pustym rozszerzeniem.
        #expect(RuleSchema.problem(for: Condition(.fileExtension, .equals, .text(""))) != nil)
    }

    @Test func composedAndDecomposedUnicodeAreEqual() {
        let decomposed = "zo\u{0301}łc\u{0301}.txt"                                          // „zółć” z akcentami rozłożonymi (nazwy z macOS)
        let snapshot = FileSnapshot(path: "/x/\(decomposed)")
        #expect(check(Condition(.fileName, .equals, .text("zółć.txt")), snapshot))
        #expect(check(Condition(.name, .contains, .text("ZÓŁĆ")), snapshot))                  // wielkość liter nie ma znaczenia
        #expect(!check(Condition(.name, .contains, .text("ZOLC")), snapshot))                  // znaki diakrytyczne mają: „ó” ≠ „o”
    }

    @Test func regexSearchesAnywhereIgnoresCaseAndHonoursInlineFlags() {
        let img = FileSnapshot(path: "/x/IMG_0042.JPG")
        #expect(check(Condition(.name, .matchesRegex, .text("img_\\d+")), img))
        #expect(check(Condition(.name, .matchesRegex, .text("^IMG")), img))
        #expect(!check(Condition(.name, .matchesRegex, .text("^0042")), img))                 // kotwica działa
        #expect(!check(Condition(.name, .matchesRegex, .text("(?-i)^img")), img))              // `(?-i)` przywraca rozróżnianie
        #expect(check(Condition(.fileName, .matchesRegex, .text("\\.(jpg|jpeg)$")), img))
    }

    @Test func anInvalidRegexNeverMatchesNotEvenWhenNegated() {
        let bad = Condition(.name, .matchesRegex, .text("("))
        #expect(!check(bad, file))
        #expect(!check(Condition(.name, .matchesRegex, .text("("), negated: true), file))
    }

    @Test func commentAndSourceURLTreatAbsenceAsEmpty() {
        let none = FileSnapshot(path: "/x/a.pdf")
        #expect(check(Condition(.comment, .isEmpty), none) && check(Condition(.sourceURL, .isEmpty), none))
        #expect(!check(Condition(.comment, .contains, .text("x")), none))
        #expect(check(Condition(.comment, .contains, .text("x"), negated: true), none))       // brak komentarza jest znany: „nie zawiera” prawdziwe
        let full = FileSnapshot(path: "/x/a.pdf", comment: "Ważna FAKTURA", sourceURLs: ["https://sklep.example/a.pdf", "https://sklep.example/"])
        #expect(check(Condition(.comment, .contains, .text("faktura")), full))
        #expect(!check(Condition(.comment, .isEmpty), full))
        #expect(check(Condition(.sourceURL, .contains, .text("SKLEP.example/a")), full))
        #expect(check(Condition(.sourceURL, .equals, .text("https://sklep.example/")), full))   // którykolwiek z adresów
        #expect(check(Condition(.sourceURL, .endsWith, .text("/a.pdf")), full))
    }
}

@Suite struct AttributeConditionTests {
    @Test func kindUsesTheWholeTypeHierarchyAndTheDescription() {
        let png = FileSnapshot(path: "/x/a.png", contentTypes: ["public.png", "public.image", "public.data"], kindDescription: "Obraz PNG")
        #expect(check(Condition(.kind, .conformsTo, .text("public.image")), png))
        #expect(check(Condition(.kind, .conformsTo, .text("PUBLIC.PNG")), png))
        #expect(!check(Condition(.kind, .conformsTo, .text("public.movie")), png))
        #expect(check(Condition(.kind, .conformsTo, .text("public.folder"), negated: true), png))
        #expect(check(Condition(.kind, .equals, .text("obraz png")), png))
        #expect(!check(Condition(.kind, .equals, .text("Obraz PNG"), negated: true), png))
        let undescribed = FileSnapshot(path: "/x/a")
        #expect(!check(Condition(.kind, .equals, .text("x")), undescribed))
        #expect(!check(Condition(.kind, .equals, .text("x"), negated: true), undescribed))     // nieznany opis: ani „tak”, ani „nie”
        #expect(check(Condition(.kind, .conformsTo, .text("public.image"), negated: true), undescribed))   // brak typów to znany zbiór pusty
    }

    @Test func sizeComparesBytesAndFoldersHaveNoSize() {
        let file = FileSnapshot(path: "/x/a", size: 1_048_576)
        #expect(check(Condition(.size, .greaterThan, .number(1_000_000)), file))
        #expect(!check(Condition(.size, .lessThan, .number(1_048_576)), file))
        #expect(check(Condition(.size, .equals, .number(1_048_576)), file))
        let folder = FileSnapshot(path: "/x/f", isDirectory: true, size: nil)
        for op in [ConditionOperator.greaterThan, .lessThan, .equals] {
            #expect(!check(Condition(.size, op, .number(1)), folder))
            #expect(!check(Condition(.size, op, .number(1), negated: true), folder))
        }
    }

    @Test func tagsLabelAndLock() {
        let file = FileSnapshot(path: "/x/a", tags: ["noDELETE", "Faktura 2026"], colorLabel: 5, isLocked: true)
        #expect(check(Condition(.tags, .contains, .text("nodelete")), file))
        #expect(check(Condition(.tags, .contains, .text("Faktura 2026")), file))
        #expect(!check(Condition(.tags, .contains, .text("Faktura")), file))                  // cały tag, nie fragment
        #expect(!check(Condition(.tags, .isEmpty), file))
        #expect(check(Condition(.tags, .isEmpty), FileSnapshot(path: "/x/b")))
        #expect(check(Condition(.colorLabel, .equals, .number(5)), file))
        #expect(!check(Condition(.colorLabel, .equals, .number(0)), file))
        #expect(check(Condition(.colorLabel, .equals, .number(0)), FileSnapshot(path: "/x/b")))
        #expect(check(Condition(.isLocked, .isTrue), file))
        #expect(check(Condition(.isLocked, .isTrue, negated: true), FileSnapshot(path: "/x/b")))
    }
}

@Suite struct DateConditionTests {
    private func added(_ date: Date?) -> FileSnapshot { FileSnapshot(path: "/x/a", dateAdded: date) }

    @Test func inLastIsCalendarBasedAndInclusiveOfItsLowerBound() {
        let week = Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 1, unit: .week)))
        #expect(check(week, added(at(2026, 10, 31))))                                          // 6 dni
        #expect(check(week, added(at(2026, 10, 30))))                                          // dokładnie 7 dni temu o tej samej porze
        #expect(!check(week, added(at(2026, 10, 30, 11, 59))))
        let month = Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 1, unit: .month)))
        #expect(check(month, added(at(2026, 10, 6))) && !check(month, added(at(2026, 10, 5))))
        let year = Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 1, unit: .year)))
        #expect(check(year, added(at(2025, 11, 6))) && !check(year, added(at(2025, 11, 5))))
        let hours = Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 3, unit: .hour)))
        #expect(check(hours, added(at(2026, 11, 6, 9, 0))) && !check(hours, added(at(2026, 11, 6, 8, 59))))
        let minutes = Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 90, unit: .minute)))
        #expect(check(minutes, added(at(2026, 11, 6, 10, 30))) && !check(minutes, added(at(2026, 11, 6, 10, 29))))
    }

    @Test func negatedInLastIsTheOldFilesCondition() {
        let notInLast = Condition(.dateAdded, .inLast, .duration(days(7)), negated: true)
        #expect(check(notInLast, added(at(2026, 10, 1))))
        #expect(!check(notInLast, added(at(2026, 11, 5))))
        #expect(!check(notInLast, added(at(2026, 11, 20))))                                    // z przyszłości: nie „stary”, więc nie do Kosza
    }

    @Test func anUnknownDateNeverMatchesEvenNegatedSoUnknownFilesAreNotTrashed() {
        let unknown = added(nil)
        for condition in [
            Condition(.dateAdded, .inLast, .duration(days(7))), Condition(.dateAdded, .inLast, .duration(days(7)), negated: true),
            Condition(.dateAdded, .isToday), Condition(.dateAdded, .isToday, negated: true),
            Condition(.dateAdded, .isBefore, .date(now), negated: true), Condition(.dateAdded, .isAfterLastMatched, negated: true),
        ] { #expect(!check(condition, unknown), "\(condition)") }
    }

    @Test func isTodayUsesTheCalendarDayNotTwentyFourHours() {
        #expect(check(Condition(.dateCreated, .isToday), FileSnapshot(path: "/x", dateCreated: at(2026, 11, 6, 0, 1))))
        #expect(check(Condition(.dateCreated, .isToday), FileSnapshot(path: "/x", dateCreated: at(2026, 11, 6, 23, 59))))
        #expect(!check(Condition(.dateCreated, .isToday), FileSnapshot(path: "/x", dateCreated: at(2026, 11, 5, 23, 59))))
        #expect(!check(Condition(.dateCreated, .isToday), FileSnapshot(path: "/x", dateCreated: at(2026, 11, 7, 0, 0))))
    }

    @Test func beforeAndAfterAreStrict() {
        let boundary = at(2026, 1, 1)
        let file = FileSnapshot(path: "/x", dateModified: boundary)
        #expect(!check(Condition(.dateModified, .isBefore, .date(boundary)), file))
        #expect(!check(Condition(.dateModified, .isAfter, .date(boundary)), file))
        #expect(check(Condition(.dateModified, .isBefore, .date(boundary.addingTimeInterval(1))), file))
        #expect(check(Condition(.dateModified, .isAfter, .date(boundary.addingTimeInterval(-1))), file))
    }

    @Test func afterLastMatchedMeansNewSinceTheRuleLastMatchedThisFile() {
        let condition = Condition(.dateAdded, .isAfterLastMatched)
        let file = added(at(2026, 11, 1))
        #expect(check(condition, file, lastMatched: nil))                                      // jeszcze nie pasował: nowy
        #expect(check(condition, file, lastMatched: at(2026, 10, 31)))
        #expect(!check(condition, file, lastMatched: at(2026, 11, 2)))
        #expect(!check(condition, file, lastMatched: at(2026, 11, 1)))                         // równe = nie nowszy
    }

    @Test func dateLastMatchedIsEngineStateAndIsEmptyMeansNeverMatched() {
        let file = FileSnapshot(path: "/x")
        #expect(check(Condition(.dateLastMatched, .isEmpty), file, lastMatched: nil))
        #expect(!check(Condition(.dateLastMatched, .isEmpty), file, lastMatched: at(2026, 11, 5)))
        #expect(check(Condition(.dateLastMatched, .inLast, .duration(days(2))), file, lastMatched: at(2026, 11, 5)))
        #expect(!check(Condition(.dateLastMatched, .inLast, .duration(days(2))), file, lastMatched: at(2026, 11, 1)))
        #expect(!check(Condition(.dateLastMatched, .inLast, .duration(days(2)), negated: true), file, lastMatched: nil))   // nigdy nie pasował: nieznane
        #expect(!check(Condition(.dateLastMatched, .isAfterLastMatched), file, lastMatched: at(2026, 11, 5)))              // bez sensu: nieobsługiwane
    }
}

@Suite struct GroupConditionTests {
    private let yes = ConditionNode.leaf(Condition(.fileExtension, .equals, .text("pdf")))
    private let no = ConditionNode.leaf(Condition(.fileExtension, .equals, .text("png")))
    private let unknown = ConditionNode.leaf(Condition(.dateAdded, .isToday))                  // plik bez daty dodania
    private let file = FileSnapshot(path: "/x/a.pdf")

    @Test func emptyGroupsFollowHazelsConventions() {
        #expect(check(.group(.all, []), file))                                                  // „zawsze”
        #expect(!check(.group(.any, []), file))
        #expect(check(.group(.none, []), file))
    }

    @Test func allAnyNoneOverKnownValues() {
        #expect(check(.group(.all, [yes, yes]), file) && !check(.group(.all, [yes, no]), file))
        #expect(check(.group(.any, [no, yes]), file) && !check(.group(.any, [no, no]), file))
        #expect(check(.group(.none, [no, no]), file) && !check(.group(.none, [yes, no]), file))
    }

    @Test func unknownPropagatesAndNeverTurnsIntoAMatch() {
        #expect(!check(.group(.all, [yes, unknown]), file))                                     // znane „tak” i nieznane: nieznane
        #expect(!check(.group(.all, [no, unknown]), file))                                      // jedno „nie” wystarcza do „nie”
        #expect(check(.group(.any, [yes, unknown]), file))                                      // jedno „tak” wystarcza
        #expect(!check(.group(.any, [no, unknown]), file))
        #expect(!check(.group(.none, [no, unknown]), file))                                     // „żaden” z nieznanym nie jest pewne
        #expect(!check(.group(.none, [yes, unknown]), file))
    }

    @Test func nestedGroupsComposeAndLeavesCanBeNegated() {
        let tree: ConditionNode = .group(.all, [
            .group(.any, [yes, no]),
            .group(.none, [.leaf(Condition(.tags, .contains, .text("noDELETE")))]),
            .leaf(Condition(.fileExtension, .equals, .text("tmp"), negated: true)),
        ])
        #expect(check(tree, file))
        #expect(!check(tree, FileSnapshot(path: "/x/a.pdf", tags: ["noDELETE"])))
    }
}

/// Reguły z eksportów Hazela użytkownika na reprezentatywnych plikach: decyzje muszą być takie, jak oczekuje użytkownik.
@Suite struct HazelRuleConditionTests {
    private func decide(_ rule: FileRule, _ snapshot: FileSnapshot, lastMatched: Date? = nil) -> Bool {
        check(rule.conditions, snapshot, lastMatched: lastMatched)
    }

    @Test func moveToTrashOnlyTakesOldUnprotectedNonFolders() {
        let rule = HazelSamples.moveToTrash
        let old = FileSnapshot(path: "/x/stary.dat", dateAdded: at(2026, 10, 1), colorLabel: 0)
        #expect(decide(rule, old))
        #expect(!decide(rule, FileSnapshot(path: "/x/nowy.dat", dateAdded: at(2026, 11, 4))))                          // 2 dni
        #expect(!decide(rule, FileSnapshot(path: "/x/chroniony.dat", dateAdded: at(2026, 10, 1), tags: ["noDELETE"])))
        #expect(!decide(rule, FileSnapshot(path: "/x/Folder", isDirectory: true, contentTypes: ["public.folder"], dateAdded: at(2026, 10, 1))))
        #expect(!decide(rule, FileSnapshot(path: "/x/bezdaty.dat", dateAdded: nil)))                                   // nieznana data: nigdy do Kosza
    }

    @Test func newlyAddedItemsAreNewSinceTheLastMatch() {
        let rule = HazelSamples.newlyAdded
        let file = FileSnapshot(path: "/x/a.pdf", dateAdded: at(2026, 11, 5))
        #expect(decide(rule, file, lastMatched: nil))
        #expect(!decide(rule, file, lastMatched: at(2026, 11, 6)))
        #expect(!decide(rule, FileSnapshot(path: "/x/F", isDirectory: true, contentTypes: ["public.folder"], dateAdded: at(2026, 11, 5))))
    }

    @Test func installTagMatchesAnyOfTheThreeExtensionsInAnyCase() {
        let rule = HazelSamples.installTag
        for name in ["a.dmg", "B.ISO", "c.Pkg"] { #expect(decide(rule, FileSnapshot(path: "/x/\(name)")), "\(name)") }
        #expect(!decide(rule, FileSnapshot(path: "/x/d.zip")))
    }

    @Test func screenshotsAndTextFiles() {
        #expect(decide(HazelSamples.screenshots, FileSnapshot(path: "/x/Zrzut ekranu Screenshot 2026-11-06.png")))
        #expect(!decide(HazelSamples.screenshots, FileSnapshot(path: "/x/zdjecie.png")))
        #expect(decide(HazelSamples.textFiles, FileSnapshot(path: "/x/mail.TXT")))
        #expect(!decide(HazelSamples.textFiles, FileSnapshot(path: "/x/mail.md")))
        #expect(decide(HazelSamples.sort, FileSnapshot(path: "/x/cokolwiek")))                                         // „zawsze”
    }
}

@Suite struct EvaluatorSchemaConsistencyTests {
    private func sample(_ kind: ValueKind) -> ConditionValue {
        switch kind {
        case .none: .none
        case .text: .text("x")
        case .size: .number(1)
        case .duration: .duration(RelativeDuration(amount: 1, unit: .day))
        case .date: .date(now)
        case .colorLabel: .number(1)
        case .count: .number(1)
        case .timeOfDay: .number(600)
        case .location: .location(latitude: 52.23, longitude: 21.01, radiusMeters: 50_000)
        case .script: .text("exit 0")
        }
    }

    private struct FakeMetadata: MetadataReading {
        func value(at path: String, key: String) -> MetadataValue? { .number(5) }
    }

    private struct FakeScripts: ConditionScriptRunning {
        func passes(language: ScriptLanguage, script: String, path: String, rule: String) -> Bool? { true }
    }

    /// Kontekst, w którym wszystkie źródła danych (Spotlight, skrypty) są dostępne.
    private var fullContext: EvaluationContext {
        EvaluationContext(now: now, dateLastMatched: now, metadata: FakeMetadata(), scripts: FakeScripts())
    }

    private func conditionFor(_ attribute: FileAttribute, _ op: ConditionOperator, _ value: ConditionValue, negated: Bool = false) -> Condition {
        Condition(attribute, op, value, negated: negated, key: attribute == .other ? "kMDItemX" : ((attribute == .contentField || attribute == .customField) ? "pole" : nil))
    }

    /// Plik ze wszystkimi atrybutami znanymi: żaden zadeklarowany w schemacie operator nie może być „nieobsługiwany”.
    private let rich: FileSnapshot = {
        var s = FileSnapshot(
        path: "/x/a.png", contentTypes: ["public.png", "public.image"], kindDescription: "Obraz PNG", size: 10, dateAdded: now, dateCreated: now,
        dateModified: now, dateLastOpened: now, tags: ["t"], colorLabel: 1, comment: "c", isLocked: true, sourceURLs: ["https://a"])
        s.contents = "treść"
        s.subfolderDepth = 1
        s.itemCount = 3
        s.dateTaken = now
        s.gps = GPSCoordinate(latitude: 52.2297, longitude: 21.0122)
        s.place = PlaceName(city: "x", area: "x", country: "x")
        s.placeAttempted = true
        s.fields = ["pole": "Wartość"]
        s.fieldsAttempted = ["pole"]
        return s
    }()

    @Test func everyDeclaredOperatorIsHandledByTheEvaluator() {
        let context = fullContext
        for attribute in FileAttribute.allCases {
            for spec in RuleSchema.operators(for: attribute) {
                let condition = conditionFor(attribute, spec.op, sample(spec.value))
                #expect(evaluator.base(condition, rich, context) != nil, "\(attribute) \(spec.op) jest w schemacie, ale ewaluator go nie obsługuje")
                #expect(RuleSchema.problem(for: condition) == nil, "\(attribute) \(spec.op)")
            }
        }
    }

    @Test func undeclaredCombinationsNeverMatch() {
        let context = fullContext
        for attribute in FileAttribute.allCases {
            let declared = Set(RuleSchema.operators(for: attribute).map(\.op))
            for op in ConditionOperator.allCases where !declared.contains(op) {
                for value in [ConditionValue.none, .text("x"), .number(1)] {
                    let condition = conditionFor(attribute, op, value)
                    #expect(evaluator.base(condition, rich, context) == nil, "\(attribute) \(op) \(value)")
                    #expect(!evaluator.matches(condition, for: rich, context: context))
                    #expect(!evaluator.matches(conditionFor(attribute, op, value, negated: true), for: rich, context: context))
                }
            }
        }
    }

    @Test func wrongValueKindsAreNotHandledEither() {
        let context = EvaluationContext(now: now)
        #expect(evaluator.base(Condition(.name, .contains, .number(1)), rich, context) == nil)
        #expect(evaluator.base(Condition(.size, .greaterThan, .text("1")), rich, context) == nil)
        #expect(evaluator.base(Condition(.dateAdded, .inLast, .text("1")), rich, context) == nil)
        #expect(evaluator.base(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 0, unit: .day))), rich, context) == nil)
        #expect(evaluator.base(Condition(.isLocked, .isTrue, .number(1)), rich, context) == nil)
    }

    @Test func positiveAndNegatedResultsAreComplementsWheneverTheValueIsKnown() {
        let context = fullContext
        for attribute in FileAttribute.allCases {
            for spec in RuleSchema.operators(for: attribute) {
                let value = sample(spec.value)
                let positive = evaluator.matches(conditionFor(attribute, spec.op, value), for: rich, context: context)
                let negated = evaluator.matches(conditionFor(attribute, spec.op, value, negated: true), for: rich, context: context)
                #expect(positive != negated, "\(attribute) \(spec.op)")
            }
        }
    }

    @Test func theEvaluatorIsSafeToUseFromManyThreads() async {
        let condition = Condition(.name, .matchesRegex, .text("^IMG_\\d+"))
        let file = FileSnapshot(path: "/x/IMG_0001.jpg")
        let results = await withTaskGroup(of: Bool.self) { group -> [Bool] in
            for i in 0..<200 {
                group.addTask {
                    evaluator.matches(Condition(.name, .matchesRegex, .text(i % 2 == 0 ? "^IMG_\\d+" : "^IMG_\(i)")), for: file, context: EvaluationContext(now: now))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.filter { $0 }.count == 100)
        _ = condition
    }
}

@Suite struct RegexNormalizationTests {
    @Test func aComposedPatternMatchesADecomposedName() {
        let decomposed = "Zdje\u{0328}cie z\u{0301}ro\u{0301}dło.jpg"                       // NFD, jak z dysku SMB
        let condition = Condition(.name, .matchesRegex, .text("^zdjęcie źródło"))
        #expect(ConditionEvaluator.matchText([decomposed], condition) == true)
    }
}
