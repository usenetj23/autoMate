import AutoMateCore
import Foundation
import Testing
@testable import AutoMateSources

@Suite struct EngfSourceTests {
    /// Program udający `engfctl`.
    private func tool(_ body: String) throws -> String {
        let path = NSTemporaryDirectory() + "engfctl-\(UUID().uuidString)"
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    private let json = #"{"filter":"Filter active","mode":"ask","lockdown":false,"paused":false,"profile":"Dom","rules":12,"findings":2,"blocklists":3,"waiting":0}"#

    @Test func statusBecomesKeys() throws {
        let path = try tool("echo '\(json)'")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let state = SystemEngfProvider(executable: path).state()
        #expect(Set(state.keys) == EngfKeys.all)
        #expect(state[EngfKeys.active] == .bool(true) && state[EngfKeys.profile] == .string("Dom") && state[EngfKeys.findings] == .int(2))
    }

    @Test func pausedOrOffIsNotActiveAndHiddenProfileHasNoKey() {
        var status = EngfStatus(filter: "Filter active", mode: "ask", lockdown: false, paused: true, profile: "", findings: 0)
        #expect(!status.isActive)
        #expect(EngfStatus.values(status)[EngfKeys.profile] == nil)
        status.paused = false
        status.filter = "Filter off: not protecting"
        #expect(!status.isActive)
    }

    /// eNGF od 0.6 mówi, czy filtr stosuje reguły, które pokazuje; starsze tego nie podaje.
    @Test func rulesNotInForceAreNoProtection() throws {
        for (extra, isActive) in [(#""rulesInForce":true,"rulesProblem":"""#, true), (#""rulesInForce":false,"rulesProblem":"x""#, false)] {
            let answer = json.dropLast() + "," + extra + "}"
            #expect(try JSONDecoder().decode(EngfStatus.self, from: Data(answer.utf8)).isActive == isActive)
        }
        #expect(try JSONDecoder().decode(EngfStatus.self, from: Data(json.utf8)).isActive)
    }

    @Test func noAnswerLeavesOnlyRunning() throws {
        let refused = try tool("exit 69"), garbage = try tool("echo nie-json"), slow = try tool("exec sleep 30")
        defer { for path in [refused, garbage, slow] { try? FileManager.default.removeItem(atPath: path) } }
        for path in [refused, garbage, slow, "/nie/ma"] {
            #expect(SystemEngfProvider(executable: path, limit: 1).state() == [EngfKeys.running: .bool(false)], "\(path)")
        }
    }

    @Test func missingProgramIsReportedAtStart() {
        #expect(throws: SourceError.self) { try SystemEngfProvider(executable: "/nie/ma").start {} }
    }
}
