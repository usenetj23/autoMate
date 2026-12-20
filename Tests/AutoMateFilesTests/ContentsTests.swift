import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import AutoMateFiles

@Suite struct ContentsConditionTests {
    private func snapshot(_ text: String?) -> FileSnapshot { var s = FileSnapshot(path: "/tmp/a.pdf"); s.contents = text; return s }
    private func matches(_ condition: Condition, _ text: String?) -> Bool {
        ConditionEvaluator().matches(.leaf(condition), for: snapshot(text), context: EvaluationContext(now: Date()))
    }

    @Test func containsAndRegexWorkCaseInsensitivelyOnTheContents() {
        #expect(matches(Condition(.contents, .contains, .text("faktura")), "Numer FAKTURA 2026/11"))
        #expect(matches(Condition(.contents, .matchesRegex, .text(#"FV/\d{4}/\d+"#)), "Dotyczy FV/2026/115 z dnia"))
        #expect(!matches(Condition(.contents, .contains, .text("umowa")), "Numer faktura"))
    }

    @Test func unknownContentsNeverMatchNotEvenWhenNegated() {
        // plik, z którego nie dało się odczytać treści, nie może wpaść pod „treść NIE zawiera X” (np. regułę kasującą)
        #expect(!matches(Condition(.contents, .contains, .text("x")), nil))
        #expect(!matches(Condition(.contents, .contains, .text("x"), negated: true), nil))
        #expect(matches(Condition(.contents, .contains, .text("x"), negated: true), "bez tego słowa"))
    }

    @Test func theSchemaOffersOnlyTheSupportedOperatorsAndValidatesRegexes() {
        #expect(RuleSchema.operators(for: .contents).map(\.op).contains(.contains) && RuleSchema.operators(for: .contents).map(\.op).contains(.matchesRegex))
        #expect(RuleSchema.problem(for: Condition(.contents, .matchesRegex, .text("([")) ) != nil)
        #expect(FileAttribute.contents.isText)
    }
}

@Suite struct ContentExtractorTests {
    private func temp(_ name: String) throws -> (String, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("content-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir.appendingPathComponent(name).path, { try? FileManager.default.removeItem(at: dir) })
    }

    private func snap(_ path: String) throws -> FileSnapshot { try SystemFileAttributes().read(path: path) }

    @Test func plainTextIsReadAndBinaryGarbageIsNot() throws {
        let (path, cleanup) = try temp("a.txt"); defer { cleanup() }
        try Data("Faktura nr 7 — żółć".utf8).write(to: URL(fileURLWithPath: path))
        #expect(SystemContentExtractor().text(at: path, snapshot: try snap(path)) == "Faktura nr 7 — żółć")
        let (bin, cleanBin) = try temp("b.dat"); defer { cleanBin() }
        try Data([0, 255, 1, 2, 3, 0, 0, 200]).write(to: URL(fileURLWithPath: bin))
        #expect(SystemContentExtractor().text(at: bin, snapshot: try snap(bin)) == nil)
    }

    @Test func bigTextFilesAreTruncatedToTheLimit() throws {
        let (path, cleanup) = try temp("big.txt"); defer { cleanup() }
        try Data(String(repeating: "a", count: SystemContentExtractor.maxBytes + 5_000).utf8).write(to: URL(fileURLWithPath: path))
        let text = SystemContentExtractor().text(at: path, snapshot: try snap(path))
        #expect((text?.utf8.count ?? 0) <= SystemContentExtractor.maxBytes)
    }

    @Test func aPDFYieldsItsTextLayer() throws {
        let (path, cleanup) = try temp("doc.pdf"); defer { cleanup() }
        try Self.writePDF("Umowa najmu lokalu numer 42", to: path)
        let text = SystemContentExtractor().text(at: path, snapshot: try snap(path))
        #expect(text?.contains("Umowa najmu") == true)
    }

    @Test func aMissingFileIsUnknownNotEmpty() {
        let ghost = FileSnapshot(path: "/tmp/nie-ma-\(UUID().uuidString).txt")
        #expect(SystemContentExtractor().text(at: ghost.path, snapshot: ghost) == nil)
    }

    @Test func textInAnImageIsRecognisedByOCR() throws {
        let (path, cleanup) = try temp("scan.png"); defer { cleanup() }
        try Self.writeImage("FAKTURA 2026", to: path)
        let text = SystemContentExtractor().text(at: path, snapshot: try snap(path))
        #expect(text?.uppercased().contains("FAKTURA") == true, "\(text ?? "nil")")
    }

    static func writePDF(_ text: String, to path: String) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        guard let context = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
    }

    static func writeImage(_ text: String, to path: String) throws {
        let size = NSSize(width: 800, height: 200)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(at: NSPoint(x: 30, y: 60), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 90), .foregroundColor: NSColor.black])
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: path))
    }
}

@Suite struct ContentsInRulesTests {
    final class CountingExtractor: ContentExtracting, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls = 0
        let text: String?
        init(_ text: String?) { self.text = text }
        func text(at path: String, snapshot: FileSnapshot) -> String? { lock.withLock { calls += 1 }; return text }
    }

    private func run(_ rules: [FileRule], extractor: CountingExtractor, file: String = "x.pdf") throws -> (RuleRunResult, FSBox) {
        let box = try FSBox()
        let path = try box.file("in/\(file)")
        let history = try FileHistoryStore(path: ":memory:")
        let operations = FSBoxOperations(trashFolder: box.path("kosz"))
        let processor = FileRuleProcessor(operations: operations, history: history, contents: extractor)
        var reserved = Set<String>()
        return (processor.process(path: path, in: WatchedFolder(path: box.path("in"), rules: rules), dryRun: true, reserved: &reserved), box)
    }

    @Test func contentsAreExtractedOnlyWhenARuleNeedsThemAndOncePerFile() throws {
        let extractor = CountingExtractor("faktura")
        let needs = FileRule(name: "Treść", conditions: .leaf(Condition(.contents, .contains, .text("faktura"))), actions: [.addTags(["f"])], continueMatching: true)
        let needsToo = FileRule(name: "Treść 2", conditions: .leaf(Condition(.contents, .contains, .text("fak"))), actions: [.addTags(["g"])])
        let (result, box) = try run([needs, needsToo], extractor: extractor); defer { box.cleanup() }
        #expect(result.matched.map(\.ruleName) == ["Treść", "Treść 2"] && extractor.calls == 1)
        let plain = CountingExtractor("x")
        let name = FileRule(name: "Nazwa", conditions: .leaf(Condition(.name, .contains, .text("x"))), actions: [.addTags(["f"])])
        let (_, box2) = try run([name], extractor: plain); defer { box2.cleanup() }
        #expect(plain.calls == 0)                                                      // reguły bez warunku na treść nie kosztują nic
    }

    @Test func anUnreadableFileIsNotMatchedByANegatedContentsRule() throws {
        let extractor = CountingExtractor(nil)
        let rule = FileRule(name: "Do Kosza", conditions: .leaf(Condition(.contents, .contains, .text("ważne"), negated: true)), actions: [.trash])
        let (result, box) = try run([rule], extractor: extractor); defer { box.cleanup() }
        #expect(result.matched.isEmpty)
    }
}
