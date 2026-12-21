import AutoMateCore
import Foundation

/// Uruchamia proces bez powłoki (argumenty przekazywane jako tablica), zbiera wyjście i pilnuje
/// limitu czasu: po jego upływie SIGTERM, a po krótkiej karencji SIGKILL. Wyjście ma limit (`maxOutputBytes`), a proces wnuka
/// trzymający potok nie zawiesza wykonawcy (`CappedPipeReader`).
public struct SystemProcessRunner: ProcessRunning {
    private static let killGrace: Duration = .seconds(2)
    public static let maxOutputBytes = CappedPipeReader.defaultLimit

    public init() {}

    public func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Koniec procesu przez `terminationHandler`, nie `waitUntilExit`: czekanie nie zajmuje wątku puli współbieżności
        // (kilka wiszących skrótów wyczerpałoby pulę i zatrzymało cały demon, łącznie z limitem czasu).
        let exit = ExitSignal()
        process.terminationHandler = { _ in exit.fire() }

        try process.run()

        return try await withTaskCancellationHandler {
            try await Self.collect(process, exit: exit, input: input, output: output, errors: errors, request: request)
        } onCancel: {
            // Zatrzymanie demona nie może zostawiać osieroconego procesu (ani pliku wejścia skrótu).
            if process.isRunning { ProcessGroup.signal(process.processIdentifier, SIGTERM) }
        }
    }

    private static func collect(
        _ process: Process, exit: ExitSignal, input: Pipe, output: Pipe, errors: Pipe, request: ProcessRequest
    ) async throws -> ProcessResult {
        let timedOut = Flag()
        let killer = Task {
            try await Task.sleep(for: request.timeout)
            guard process.isRunning else { return }
            timedOut.set()
            ProcessGroup.signal(process.processIdentifier, SIGTERM)
            try await Task.sleep(for: killGrace)
            if process.isRunning { ProcessGroup.signal(process.processIdentifier, SIGKILL) }
        }

        // Wyjście czytane na bieżąco (pełny bufor potoku zakleszczyłby proces), z limitem.
        let out = CappedPipeReader(output.fileHandleForReading, limit: maxOutputBytes)
        let err = CappedPipeReader(errors.fileHandleForReading, limit: maxOutputBytes)
        let writer = input.fileHandleForWriting
        // Zapis wejścia poza wątkami współbieżności: proces, który go nie czyta, blokowałby zapis większy niż bufor potoku.
        DispatchQueue.global(qos: .utility).async {
            if let data = request.stdin { try? writer.write(contentsOf: data) }
            try? writer.close()
        }

        await exit.wait()
        killer.cancel()
        let (stdout, stderr) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: (out.finish(), err.finish())) }
        }

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self),
            timedOut: timedOut.value)
    }

    /// Jednorazowy sygnał końca procesu dla `async` (handler może przyjść przed `wait` albo po nim).
    final class ExitSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private var waiter: CheckedContinuation<Void, Never>?

        func fire() {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                fired = true
                defer { waiter = nil }
                return waiter
            }
            pending?.resume()
        }

        func wait() async {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock { () -> Bool in
                    if fired { return true }
                    waiter = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        var value: Bool { lock.withLock { raised } }
        func set() { lock.withLock { raised = true } }
    }
}
