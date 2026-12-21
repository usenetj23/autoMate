import AutoMateCore
import Foundation

public struct FileProcessResult: Equatable, Sendable {
    public var status: Int32
    public var output: String
    public var timedOut: Bool
}

/// Uruchamianie procesów systemowych (rozpakowanie, otwarcie w aplikacji) bez powłoki: argumenty zawsze tablicą.
public protocol FileProcessRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult
    /// Z dodatkowymi zmiennymi środowiska (skrypty dostają `AUTOMATE_*`). Domyślnie je pomija.
    func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) throws -> FileProcessResult
}

extension FileProcessRunning {
    public func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) throws -> FileProcessResult {
        try run(executable, arguments, timeout: timeout)
    }
}

public struct SystemFileProcessRunner: FileProcessRunning {
    /// Najwyżej tyle bajtów wyjścia trzymamy w pamięci (reszta jest odrzucana): skrypt nie może wypisać gigabajtów do pamięci programu.
    public static let maxOutputBytes = 65_536

    public init() {}

    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        try run(executable, arguments, environment: [:], timeout: timeout)
    }

    public func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) throws -> FileProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if !environment.isEmpty { process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new } }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // Wyjście czytane na bieżąco z limitem; potomek (`cmd &`) trzymający potok nie zawiesza wykonawcy (`CappedPipeReader`).
        let collected = CappedPipeReader(pipe.fileHandleForReading, limit: Self.maxOutputBytes)
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            ProcessGroup.signal(process.processIdentifier, SIGTERM)
            if finished.wait(timeout: .now() + 2) == .timedOut {
                ProcessGroup.signal(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
        }
        let output = collected.finish()
        return FileProcessResult(
            status: timedOut ? -1 : process.terminationStatus, output: String(decoding: output, as: UTF8.self), timedOut: timedOut)
    }
}
