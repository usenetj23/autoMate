import Foundation
import Testing
@testable import AutoMateActions

/// Testy na prawdziwych procesach systemowych (/bin/echo, /bin/cat, /bin/sleep).
@Suite("SystemProcessRunner")
struct SystemProcessRunnerTests {
    private let runner = SystemProcessRunner()

    private func request(
        _ executable: String, _ arguments: [String] = [], stdin: Data? = nil, timeout: Duration = .seconds(10)
    ) -> ProcessRequest {
        ProcessRequest(executable: executable, arguments: arguments, stdin: stdin, timeout: timeout)
    }

    @Test("zbiera stdout i kod wyjścia 0")
    func capturesStdout() async throws {
        let result = try await runner.run(request("/bin/echo", ["cześć", "$HOME; ls"]))
        #expect(result.exitCode == 0)
        #expect(result.stdout == "cześć $HOME; ls\n")      // brak powłoki: nic się nie rozwija
        #expect(!result.timedOut)
    }

    @Test("przekazuje stdin")
    func passesStdin() async throws {
        let result = try await runner.run(request("/bin/cat", stdin: Data("z wejścia".utf8)))
        #expect(result.stdout == "z wejścia")
    }

    @Test("niezerowy kod wyjścia i stderr")
    func nonZeroExit() async throws {
        let result = try await runner.run(request("/bin/sh", ["-c", "echo błąd >&2; exit 3"]))
        #expect(result.exitCode == 3)
        #expect(result.stderr == "błąd\n")
    }

    @Test("limit czasu zabija proces i ustawia timedOut")
    func timeoutKills() async throws {
        let started = Date()
        let result = try await runner.run(request("/bin/sleep", ["30"], timeout: .milliseconds(200)))
        #expect(result.timedOut)
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test("duże wyjście nie zakleszcza procesu (bufor potoku)")
    func largeOutput() async throws {
        let result = try await runner.run(request("/bin/sh", ["-c", "yes x | head -c 500000"]))
        #expect(result.stdout.utf8.count == 500_000)
    }

    @Test("wyjście ponad limit jest obcinane, a nie trzymane w pamięci")
    func outputIsCapped() async throws {
        let bytes = SystemProcessRunner.maxOutputBytes + 300_000
        let result = try await runner.run(request("/bin/sh", ["-c", "yes x | head -c \(bytes)"]))
        #expect(result.stdout.utf8.count == SystemProcessRunner.maxOutputBytes)
    }

    @Test("proces wnuka trzymający potok nie zawiesza wykonawcy")
    func backgroundGrandchildDoesNotBlock() async throws {
        let started = Date()
        let result = try await runner.run(request("/bin/sh", ["-c", "echo gotowe; /bin/sleep 20 &"]))
        #expect(result.stdout == "gotowe\n" && result.exitCode == 0)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test("nieistniejący program kończy się błędem, nie crashem")
    func missingExecutable() async {
        await #expect(throws: (any Error).self) {
            try await runner.run(request("/nie/ma/takiego"))
        }
    }

    @Test("anulowanie zadania kończy proces potomny, zamiast zostawiać go działającego")
    func cancellationTerminatesChild() async throws {
        let runner = self.runner
        let started = ContinuousClock.now
        let task = Task { try await runner.run(request("/bin/sleep", ["30"], timeout: .seconds(60))) }
        try await Task.sleep(for: .milliseconds(300))      // proces zdążył wystartować
        task.cancel()
        let result = try await task.value

        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(result.exitCode != 0)
    }
}
