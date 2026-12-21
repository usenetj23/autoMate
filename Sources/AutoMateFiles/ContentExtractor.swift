import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Granica z odczytem treści plików: w testach atrapa, produkcyjnie `SystemContentExtractor`.
public protocol ContentExtracting: Sendable {
    /// Tekst pliku albo `nil`, gdy go nie ma, nie da się go odczytać albo rodzaj nie jest obsługiwany (nigdy „pusty tekst” w zastępstwie).
    func text(at path: String, snapshot: FileSnapshot) -> String?
}

/// Treść z pliku tekstowego, warstwy tekstowej PDF i obrazu (OCR przez Vision). Limity: 1 MiB tekstu, 50 stron PDF, 30 s OCR.
public struct SystemContentExtractor: ContentExtracting {
    public static let maxBytes = 1_048_576
    public static let maxPDFPages = 50
    public static let ocrTimeout: TimeInterval = 30

    public init() {}

    public func text(at path: String, snapshot: FileSnapshot) -> String? {
        guard !snapshot.isDirectory, FileManager.default.isReadableFile(atPath: path), !DatalessFile.isDataless(path) else { return nil }
        let types = snapshot.contentTypes
        if types.contains("com.adobe.pdf") { return pdf(path) }
        if types.contains("public.image") { return ocr(path) }
        if types.contains("public.text") || types.contains("public.plain-text") || Self.textExtensions.contains(snapshot.fileExtension.lowercased()) {
            return plain(path)
        }
        return nil
    }

    static let textExtensions: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "yaml", "yml", "log", "html", "htm", "rtf", "ics", "gpx", "tcx", "srt", "swift", "py", "sh"]

    /// Początek pliku (do `maxBytes`), tylko gdy jest poprawnym UTF-8 (z uciętym ostatnim znakiem wielobajtowym) i bez bajtów zerowych.
    private func plain(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: Self.maxBytes), !data.contains(0) else { return nil }
        for _ in 0..<4 {
            if let text = String(data: data, encoding: .utf8) { return text }
            data.removeLast()                                                   // ucięty znak wielobajtowy na granicy limitu
            if data.isEmpty { return nil }
        }
        return nil
    }

    private func pdf(_ path: String) -> String? {
        guard let document = PDFDocument(url: URL(fileURLWithPath: path)), !document.isLocked else { return nil }
        var out = ""
        for index in 0..<min(document.pageCount, Self.maxPDFPages) {
            if let page = document.page(at: index)?.string { out += page + "\n" }
            if out.utf8.count >= Self.maxBytes { break }
        }
        return out.isEmpty ? nil : String(out.prefix(Self.maxBytes))
    }

    /// Rozpoznanie tekstu na obrazie. Limit czasu: żądanie Vision idzie w tle, a wołający czeka najwyżej `ocrTimeout`.
    private func ocr(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let finished = DispatchSemaphore(value: 0)
        let box = ResultBox()
        DispatchQueue.global(qos: .utility).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(url: url)
            if (try? handler.perform([request])) != nil {
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                box.set(lines.isEmpty ? nil : lines.joined(separator: "\n"))
            }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + Self.ocrTimeout) == .success else { return nil }
        return box.value
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        func set(_ value: String?) { lock.withLock { stored = value } }
        var value: String? { lock.withLock { stored } }
    }
}
