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
