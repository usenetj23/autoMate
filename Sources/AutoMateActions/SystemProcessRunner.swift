import Foundation

/// Uruchamia proces bez powłoki (argumenty przekazywane jako tablica), zbiera wyjście i pilnuje
/// limitu czasu: po jego upływie SIGTERM, a po krótkiej karencji SIGKILL.
public struct SystemProcessRunner: ProcessRunning {
    private static let killGrace: Duration = .seconds(2)

    public init() {}

    public func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        try process.run()

        return try await withTaskCancellationHandler {
            try await Self.collect(process, input: input, output: output, errors: errors, request: request)
        } onCancel: {
            // Zatrzymanie demona nie może zostawiać osieroconego procesu (ani pliku wejścia skrótu).
            if process.isRunning { process.terminate() }
        }
    }

    private static func collect(
        _ process: Process, input: Pipe, output: Pipe, errors: Pipe, request: ProcessRequest
    ) async throws -> ProcessResult {
        let timedOut = Flag()
        let killer = Task {
            try await Task.sleep(for: request.timeout)
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
            try await Task.sleep(for: killGrace)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        // Wyjście czytane równolegle, żeby pełny bufor potoku nie zakleszczył procesu.
        async let out = readAll(output.fileHandleForReading)
        async let err = readAll(errors.fileHandleForReading)
        if let data = request.stdin { try? input.fileHandleForWriting.write(contentsOf: data) }
        try? input.fileHandleForWriting.close()

        let (stdout, stderr) = await (out, err)
        await Task.detached { process.waitUntilExit() }.value
        killer.cancel()

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self),
            timedOut: timedOut.value)
    }

    private static func readAll(_ handle: FileHandle) async -> Data {
        await Task.detached { (try? handle.readToEnd()) ?? Data() }.value
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        var value: Bool { lock.withLock { raised } }
        func set() { lock.withLock { raised = true } }
    }
}
