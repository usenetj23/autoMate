import Foundation

public struct ProcessRequest: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let stdin: Data?
    public let timeout: Duration

    public init(executable: String, arguments: [String], stdin: Data? = nil, timeout: Duration) {
        self.executable = executable
        self.arguments = arguments
        self.stdin = stdin
        self.timeout = timeout
    }
}

public struct ProcessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

/// Uruchamianie procesów zewnętrznych za protokołem — logika mostka testuje się bez systemu.
public protocol ProcessRunning: Sendable {
    func run(_ request: ProcessRequest) async throws -> ProcessResult
}
