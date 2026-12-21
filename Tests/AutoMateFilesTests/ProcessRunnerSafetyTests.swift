import Foundation
import Testing
@testable import AutoMateFiles

@Suite(.timeLimit(.minutes(1))) struct ProcessRunnerSafetyTests {
    @Test func aBackgroundGrandchildHoldingThePipeCannotHangTheRunner() throws {
        let started = Date()
        let result = try SystemFileProcessRunner().run("/bin/sh", ["-c", "sleep 20 & echo gotowe"], timeout: 10)
        #expect(result.output.contains("gotowe") && result.status == 0 && !result.timedOut)
        #expect(Date().timeIntervalSince(started) < 8)                       // bez poprawki czekałoby ~20 s na koniec wnuczka
    }

    @Test func outputIsCappedInMemory() throws {
        let result = try SystemFileProcessRunner().run("/usr/bin/yes", ["AAAAAAAAAAAAAAAA"], timeout: 1)
        #expect(result.timedOut)
        #expect(result.output.utf8.count <= SystemFileProcessRunner.maxOutputBytes + 4096)
    }

    @Test func environmentIsPassedToTheChild() throws {
        let result = try SystemFileProcessRunner().run("/bin/sh", ["-c", "echo $AUTOMATE_FILE"], environment: ["AUTOMATE_FILE": "/tmp/x y"], timeout: 5)
        #expect(result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "/tmp/x y")
    }
}

@Suite struct ProcessGroupKillTests {
    @Test func aTimedOutScriptTakesItsChildrenWithIt() throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("child-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: pidFile) }
        let result = try SystemFileProcessRunner().run("/bin/sh", ["-c", "sleep 60 & echo $! > '\(pidFile)'; wait"], timeout: 1)
        #expect(result.timedOut)
        let child = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        var alive = kill(child, 0) == 0
        for _ in 0..<50 where alive { usleep(20_000); alive = kill(child, 0) == 0 }
        #expect(!alive)                                                                   // `sleep` nie został sierotą
    }
}
