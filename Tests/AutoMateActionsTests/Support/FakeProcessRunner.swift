import Foundation
@testable import AutoMateActions

/// Zapisuje żądania; opcjonalnie czyta pliki wejściowe w trakcie wywołania (zanim zostaną usunięte).
final class FakeProcessRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ProcessRequest] = []
    private var inputFiles: [String] = []
    private var result: Result<ProcessResult, any Error> = .success(.init(exitCode: 0, stdout: "", stderr: "", timedOut: false))

    var requests: [ProcessRequest] { lock.withLock { recorded } }
    /// Zawartość pliku podanego po `--input-path`, odczytana w chwili wywołania.
    var capturedInputFiles: [String] { lock.withLock { inputFiles } }
    func setResult(_ result: Result<ProcessResult, any Error>) { lock.withLock { self.result = result } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        if let index = request.arguments.firstIndex(of: "--input-path"),
           request.arguments.indices.contains(index + 1),
           let text = try? String(contentsOfFile: request.arguments[index + 1], encoding: .utf8) {
            lock.withLock { inputFiles.append(text) }
        }
        return try lock.withLock {
            recorded.append(request)
            return try result.get()
        }
    }
}
