import Foundation
import Testing
@testable import AutoMateFiles

/// Retencja: baza nie może rosnąć bez końca (dziennik, pamięć ścieżek, dopasowania reguł osieroconych przez usunięte pliki).
@Suite struct FileHistoryRetentionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400
    private let folder = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let rule = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    private func entry(ageDays: Double, source: String = "/x/a") -> HistoryEntry {
        HistoryEntry(timestamp: now.addingTimeInterval(-ageDays * day), batchID: UUID(), folderID: folder, ruleID: rule, ruleName: "R",
                     action: "move", sourcePath: source, destinationPath: nil, status: .applied)
    }

    private func policy(minKeep: Int = 3, maxKeep: Int = 1000) -> FileHistoryRetention {
        FileHistoryRetention(historyMaxAgeDays: 90, historyMinKeep: minKeep, historyMaxKeep: maxKeep, pathsMaxAgeDays: 180, matchesMaxAgeDays: 180, checksMaxAgeDays: 90)
    }

    @Test func oldHistoryGoesButTheNewestMinimumIsAlwaysKept() throws {
        let store = try FileHistoryStore(path: ":memory:")
        for age in [1.0, 2, 100, 120, 200, 300] { try store.append(entry(ageDays: age)) }
        let report = try store.applyRetention(policy(minKeep: 3), now: now)
        #expect(report.historyDeleted == 3)
        #expect(try store.count() == 3)             // 100, 120, 200 i 300 dni: starsze niż 90, ale 3 najnowsze zostają
        // same stare wpisy: i tak zostają 3 najnowsze
        try store.clearHistory()
        for age in [200.0, 300, 400, 500] { try store.append(entry(ageDays: age)) }
        _ = try store.applyRetention(policy(minKeep: 3), now: now)
        #expect(try store.count() == 3)
    }

    @Test func theHardCeilingCapsEvenFreshHistory() throws {
        let store = try FileHistoryStore(path: ":memory:")
        for i in 0..<20 { try store.append(entry(ageDays: Double(i) / 100)) }
        let report = try store.applyRetention(policy(minKeep: 3, maxKeep: 10), now: now)
        #expect(report.historyDeleted == 10)
        #expect(try store.count() == 10)
    }

    @Test func pathsNotSeenForTheLimitAreForgottenButSeenOnesStay() throws {
        let store = try FileHistoryStore(path: ":memory:")
        func record(_ path: String, ageDays: Double) -> PathRecord {
            PathRecord(path: path, folderID: folder, identity: FileIdentity(device: 1, inode: UInt64(path.count)), lastSeen: now.addingTimeInterval(-ageDays * day))
        }
        try store.remember(record("/x/old", ageDays: 200))
        try store.remember(record("/x/fresh", ageDays: 5))
        let report = try store.applyRetention(policy(), now: now)
        #expect(report.pathsDeleted == 1)
        #expect(try store.pathRecord("/x/fresh") != nil)
        #expect(try store.pathRecord("/x/old") == nil)
    }

    @Test func matchesOfDeletedFilesAreDroppedOnlyWhenOldAndUnknown() throws {
        let store = try FileHistoryStore(path: ":memory:")
        let known = FileIdentity(device: 1, inode: 10), orphanOld = FileIdentity(device: 1, inode: 11), orphanFresh = FileIdentity(device: 1, inode: 12)
        try store.remember(PathRecord(path: "/x/known", folderID: folder, identity: known, lastSeen: now))
        try store.setMatched(rule: rule, identity: known, at: now.addingTimeInterval(-400 * day))     // plik wciąż istnieje: daty nie ruszamy
        try store.setMatched(rule: rule, identity: orphanOld, at: now.addingTimeInterval(-400 * day))
        try store.setMatched(rule: rule, identity: orphanFresh, at: now.addingTimeInterval(-10 * day))
        let report = try store.applyRetention(policy(), now: now)
        #expect(report.matchesDeleted == 1)
        #expect(try store.dateLastMatched(rule: rule, identity: known) != nil)
        #expect(try store.dateLastMatched(rule: rule, identity: orphanOld) == nil)
        #expect(try store.dateLastMatched(rule: rule, identity: orphanFresh) != nil)
    }

    @Test func theCallHistoryIsTrimmedByAgeToo() throws {
        let store = try FileHistoryStore(path: ":memory:")
        func check(_ path: String, ageDays: Double) -> RuleCheck {
            RuleCheck(timestamp: now.addingTimeInterval(-ageDays * day), folderID: folder, ruleID: rule, ruleName: "R", path: path, modified: nil, outcome: .notMatched)
        }
        try store.recordCheck(check("/x/old", ageDays: 120))
        try store.recordCheck(check("/x/fresh", ageDays: 3))
        let report = try store.applyRetention(policy(), now: now)
        #expect(report.checksDeleted == 1)
        #expect(try store.checks().map(\.path) == ["/x/fresh"])
    }

    @Test func retentionIsIdempotentAndReportsNothingToDoTheSecondTime() throws {
        let store = try FileHistoryStore(path: ":memory:")
        for age in [1.0, 200, 300, 400] { try store.append(entry(ageDays: age)) }
        _ = try store.applyRetention(policy(), now: now)
        let again = try store.applyRetention(policy(), now: now)
        #expect(again.totalDeleted == 0)
    }

    @Test func compactingShrinksTheFileAfterBigCleanups() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ret-\(UUID().uuidString)/h.sqlite").path
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let store = try FileHistoryStore(path: path)
        for i in 0..<3000 { try store.append(entry(ageDays: 200 + Double(i) / 1000, source: "/x/" + String(repeating: "dlugasciezka", count: 10) + "\(i)")) }
        func size() -> Int { [path, path + "-wal"].reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1)[.size]) as? Int) ?? 0) } }
        let before = size()
        let report = try store.applyRetention(policy(minKeep: 5), now: now)
        #expect(report.compacted)
        let after = size()
        #expect(after < before)
    }
}
