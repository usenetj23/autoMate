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
        let collected = LockedData(limit: Self.maxOutputBytes)
        let reachedEnd = DispatchSemaphore(value: 0)
        // Wyjście czytane na bieżąco: pełny bufor potoku zawiesiłby proces potomny. Pusty odczyt to koniec strumienia.
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                reachedEnd.signal()
            } else {
                collected.append(chunk)
            }
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
        }
        // Proces się skończył, ale jego potomek (`cmd &`) może wciąż trzymać koniec potoku: czekamy na koniec strumienia krótko,
        // a nie w nieskończoność (blokujący odczyt zawiesiłby wykonawcę akcji aż do końca wnuczka).
        _ = reachedEnd.wait(timeout: .now() + 0.5)
        pipe.fileHandleForReading.readabilityHandler = nil
        try? pipe.fileHandleForReading.close()
        return FileProcessResult(
            status: timedOut ? -1 : process.terminationStatus, output: String(decoding: collected.data, as: UTF8.self), timedOut: timedOut)
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ data: Data) { lock.withLock { if buffer.count < limit { buffer.append(data.prefix(limit - buffer.count)) } } }
    var data: Data { lock.withLock { buffer } }
}
