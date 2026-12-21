import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AutoMateFiles

private struct FakeExtractor: FieldExtracting {
    var answers: [String: FieldExtraction]
    final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func bump() { l.withLock { n += 1 } }; var value: Int { l.withLock { n } } }
    let counter = Counter()
    func extract(_ description: String, from text: String) -> FieldExtraction { counter.bump(); return answers[description] ?? .notFound }
}

private struct FixedText: ContentExtracting {
    let text: String?
    func text(at path: String, snapshot: FileSnapshot) -> String? { text }
}

@Suite struct EXIFDateTests {
    @Test func theOffsetShiftsTheMomentAndTheFallbackZoneIsUsedWithoutOne() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let withOffset = try #require(EXIFDate.parse("2026:11:07 14:03:09", offset: "+01:00", fallbackTimeZone: utc))
        let noOffset = try #require(EXIFDate.parse("2026:11:07 14:03:09", offset: nil, fallbackTimeZone: utc))
        #expect(noOffset.timeIntervalSince(withOffset) == 3600)                                  // 14:03 w +01:00 to 13:03 UTC
        #expect(EXIFDate.parse("2026:11:07 14:03:09", offset: "-05:30", fallbackTimeZone: utc)!.timeIntervalSince(noOffset) == 5.5 * 3600)
        #expect(EXIFDate.parse("2026:11:07 14:03:09", offset: "nonsense", fallbackTimeZone: utc) == noOffset)
        #expect(EXIFDate.parse("0000:00:00 00:00:00", offset: nil) == nil && EXIFDate.parse("zły", offset: nil) == nil)
        #expect(EXIFDate.timeZone(fromOffset: "Z")?.secondsFromGMT() == 0 && EXIFDate.timeZone(fromOffset: "+0530")?.secondsFromGMT() == 19800)
        #expect(EXIFDate.timeZone(fromOffset: "+25:00") == nil)
    }

    @Test func aRealJPEGWithModernExifFieldsIsReadWithItsTimeZone() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let url = URL(fileURLWithPath: box.path("zdjecie.jpg"))
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:11:07 14:03:09", "OffsetTimeOriginal" as CFString: "+09:00"]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let taken = try #require(EXIFDate.read(at: url, fallbackTimeZone: TimeZone(secondsFromGMT: 0)!))
        #expect(taken == ISO8601DateFormatter().date(from: "2026-11-07T05:03:09Z"))               // 14:03 w +09:00
        #expect(try SystemFileAttributes().read(path: url.path).dateTaken == taken)
    }

    @Test func dateTakenWorksInConditionsAndPatterns() throws {
        var s = FileSnapshot(path: "/x/a.jpg")
        s.dateTaken = ISO8601DateFormatter().date(from: "2025-03-09T10:00:00Z")
        #expect(ConditionEvaluator().matches(.leaf(Condition(.dateTaken, .isBefore, .date(Date()))), for: s, context: EvaluationContext()))
        #expect(!ConditionEvaluator().matches(.leaf(Condition(.dateTaken, .isBefore, .date(Date()))), for: FileSnapshot(path: "/x/b.jpg"), context: EvaluationContext()))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let renderer = PatternRenderer(calendar: cal, locale: Locale(identifier: "pl_PL"))
        #expect(try renderer.render(FilePattern("{taken.year}-{taken.month}"), for: s, now: Date()) == "2025-03")
        #expect(throws: PatternRenderError.self) { try renderer.render(FilePattern("{taken.year}"), for: FileSnapshot(path: "/x/b.jpg"), now: Date()) }
        #expect(FilePattern("~/Zdjęcia/{taken.year}").destinationProblem == nil)
    }
}

@Suite struct FieldExtractionTests {
    @Test func theAnswerIsCleanedAndNoneMeansNotFound() {
        #expect(SystemFieldExtractor.interpret("  \"PL61 1090 1014\"\nWyjaśnienie") == .value("PL61 1090 1014"))
        #expect(SystemFieldExtractor.interpret("NONE") == .notFound && SystemFieldExtractor.interpret("brak") == .notFound && SystemFieldExtractor.interpret("  \n ") == .notFound)
    }

    @Test func valuesAreMadeSafeForNamesAndPaths() {
        #expect(FieldValue.sanitized("../../etc/passwd") == "-..-etc-passwd")
        #expect(FieldValue.sanitized("..") == "" && FieldValue.sanitized(".") == "" && FieldValue.sanitized(" . ") == "")
        #expect(FieldValue.sanitized("a/b:c\\d\ne").contains("/") == false && FieldValue.sanitized("a/b:c\\d\ne") == "a-b-c-d e")
        #expect(FieldValue.sanitized(String(repeating: "x", count: 500)).count == 120)
        #expect(FieldValue.isValidName("numer_konta") && !FieldValue.isValidName("") && !FieldValue.isValidName("a b") && !FieldValue.isValidName("a.b"))
    }

    private func run(_ rules: [FileRule], extractor: FakeExtractor, text: String? = "Wyciąg z konta PL61 za listopad", dryRun: Bool = false) throws -> (RuleRunResult, FSBox) {
        let box = try FSBox()
        let file = try box.file("in/wyciag.txt")
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: try FileHistoryStore(path: ":memory:"),
                                          contents: FixedText(text: text), fieldExtractor: extractor)
        var reserved = Set<String>()
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: rules)
        return (processor.process(path: file, in: folder, dryRun: dryRun, reserved: &reserved), box)
    }

    private func extractRule(_ actions: [FileAction], continueMatching: Bool = false) -> FileRule {
        FileRule(name: "Pole", conditions: .leaf(Condition(.contentField, .containsField, .text("numer konta"), key: "konto")), actions: actions, continueMatching: continueMatching)
    }

    @Test func anExtractedFieldDrivesTheTargetPathAndLaterRulesSeeIt() throws {
        let extractor = FakeExtractor(answers: ["numer konta": .value("PL61 1090")])
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/wyciag.txt")
        let moveRule = extractRule([.move(destination: FilePattern(box.path("out") + "/{field.konto}"), conflict: .number)], continueMatching: true)
        let tagRule = FileRule(name: "Po polu", conditions: .leaf(Condition(.customField, .contains, .text("pl61"), key: "konto")), actions: [.addTags(["konto"])])
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: try FileHistoryStore(path: ":memory:"),
                                          contents: FixedText(text: "treść"), fieldExtractor: extractor)
        var reserved = Set<String>()
        let result = processor.process(path: file, in: WatchedFolder(path: box.path("in"), previewOnly: false, rules: [moveRule, tagRule]), dryRun: false, reserved: &reserved)
        #expect(box.exists("out/PL61 1090/wyciag.txt") && !box.exists("in/wyciag.txt"), "\(result.matched.map(\.ruleName))")
        #expect(result.matched.map(\.ruleName) == ["Pole", "Po polu"])
        #expect(extractor.counter.value == 1)                                                    // model zapytany raz, mimo dwóch reguł
    }

    @Test func aMissingFieldDoesNotMatchAndAnUnavailableModelIsUnknownEvenWhenNegated() throws {
        let (r1, b1) = try run([extractRule([.trash])], extractor: FakeExtractor(answers: ["numer konta": .notFound])); defer { b1.cleanup() }
        #expect(r1.matched.isEmpty && b1.exists("in/wyciag.txt"))
        let negated = FileRule(name: "Brak pola", conditions: .leaf(Condition(.contentField, .containsField, .text("numer konta"), negated: true, key: "konto")), actions: [.trash])
        let (r2, b2) = try run([negated], extractor: FakeExtractor(answers: ["numer konta": .notFound])); defer { b2.cleanup() }
        #expect(r2.matched.count == 1)                                                           // znany brak pola: negacja działa
        let (r3, b3) = try run([negated], extractor: FakeExtractor(answers: ["numer konta": .unavailable("niegotowy")])); defer { b3.cleanup() }
        #expect(r3.matched.isEmpty && b3.exists("in/wyciag.txt"))                                // model niedostępny: nigdy do Kosza
        let (r4, b4) = try run([negated], extractor: FakeExtractor(answers: [:]), text: nil); defer { b4.cleanup() }
        #expect(r4.matched.isEmpty)                                                              // brak treści: nieznane
    }

    @Test func aFieldTokenWithoutAFieldBlocksTheActionInsteadOfWritingGarbage() throws {
        let (result, box) = try run([FileRule(name: "Bez pola", actions: [.rename(pattern: FilePattern("{field.konto}.txt"), conflict: .number)])], extractor: FakeExtractor(answers: [:]))
        defer { box.cleanup() }
        #expect(box.exists("in/wyciag.txt"))
        #expect(result.matched.first?.outcomes.first?.planned.status != .willRun)
        #expect(FilePattern("{field.konto}").destinationProblem != nil)                           // względna: nie ścieżka, ale składnia tokenu jest poprawna
        #expect(FilePattern("~/A/{field.zła nazwa}").destinationProblem != nil && FilePattern("~/A/{field.konto}").destinationProblem == nil)
    }

    @Test func yamlKeepsTheFieldConditions() throws {
        let rule = FileRule(name: "R", conditions: .group(.all, [
            .leaf(Condition(.contentField, .containsField, .text("daty wyciągu"), key: "daty")),
            .leaf(Condition(.customField, .contains, .text("2026"), key: "daty")),
        ]), actions: [.rename(pattern: FilePattern("{field.daty}.pdf"), conflict: .number)])
        let again = try FileRuleFile.parse(yaml: FileRuleFile.encode(FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [rule])])))
        #expect(again.folders[0].rules[0] == rule)
        #expect(RuleSchema.problem(for: Condition(.contentField, .containsField, .text("x"), key: "zła nazwa")) != nil)
    }
}

private final class CountingText: ContentExtracting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    func text(at path: String, snapshot: FileSnapshot) -> String? { lock.withLock { calls += 1 }; return "faktura" }
}

@Suite struct CostlyConditionTests {
    @Test func contentsAreNotReadWhenCheapConditionsAlreadyDecide() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/zdjecie.jpg")
        let reader = CountingText()
        let rule = FileRule(name: "Faktury PDF", conditions: .group(.all, [
            .leaf(Condition(.fileExtension, .equals, .text("pdf"))), .leaf(Condition(.contents, .contains, .text("faktura"))),
        ]), actions: [.addTags(["f"])])
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: try FileHistoryStore(path: ":memory:"),
                                          contents: reader)
        var reserved = Set<String>()
        let result = processor.process(path: file, in: WatchedFolder(path: box.path("in"), previewOnly: false, rules: [rule]), dryRun: false, reserved: &reserved)
        #expect(result.matched.isEmpty)
        #expect(reader.count == 0)                                                              // rozszerzenie rozstrzygnęło, OCR nie ruszył
    }
}
