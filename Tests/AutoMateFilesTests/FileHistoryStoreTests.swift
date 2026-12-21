import Foundation
import SQLite3
import Testing
@testable import AutoMateFiles

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let folder = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
private let rule = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

private func memory() throws -> FileHistoryStore { try FileHistoryStore(path: ":memory:") }

private func entry(
    _ offset: TimeInterval = 0, status: HistoryStatus = .applied, source: String = "/x/a.pdf", destination: String? = "/y/a.pdf",
    batch: UUID = UUID(), rule: UUID = rule, undoable: Bool = true, payload: String? = nil, identity: FileIdentity? = nil
) -> HistoryEntry {
    HistoryEntry(
        timestamp: t0.addingTimeInterval(offset), batchID: batch, folderID: folder, ruleID: rule, ruleName: "R", action: "move",
        sourcePath: source, destinationPath: destination, status: status, resultIdentity: identity, undoable: undoable, undoPayload: payload)
}

private func tempPath() -> String {
    FileManager.default.temporaryDirectory.appendingPathComponent("fh-\(UUID().uuidString)/historia.sqlite").path
}

@Suite struct FileHistoryMigrationTests {
    @Test func aFreshDatabaseGetsTheLatestSchemaAndReopeningDoesNotRepeatIt() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let store = try FileHistoryStore(path: path)
        #expect(try store.schemaVersion == FileHistoryMigrations.latestVersion)
        try store.append(entry())
        let reopened = try FileHistoryStore(path: path)
        #expect(try reopened.schemaVersion == FileHistoryMigrations.latestVersion)
        #expect(try reopened.count() == 1)                                           // dane przeżyły ponowne otwarcie
    }

    @Test func theDatabaseFileIsPrivateAndItsDirectoryIsCreated() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        _ = try FileHistoryStore(path: path)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aDatabaseNewerThanThisProgramIsRefusedUntouched() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let store = try FileHistoryStore(path: path, migrations: FileHistoryMigrations.all + [
            FileHistoryMigration(version: 99, statements: ["CREATE TABLE przyszlosc (x INTEGER)"]),
        ])
        try store.append(entry())
        #expect(throws: FileHistoryError.newerSchema(found: 99, supported: FileHistoryMigrations.latestVersion)) {
            _ = try FileHistoryStore(path: path)
        }
        let again = try FileHistoryStore(path: path, migrations: FileHistoryMigrations.all + [FileHistoryMigration(version: 99, statements: [])])
        #expect(try again.count() == 1)                                              // odmowa niczego nie zmieniła
    }

    @Test func aFailingMigrationRollsBackEntirelyAndLeavesTheVersionUnchanged() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        _ = try FileHistoryStore(path: path)
        let broken = FileHistoryMigration(version: FileHistoryMigrations.latestVersion + 1, statements: ["CREATE TABLE dodatkowa (x INTEGER)", "TO NIE JEST SQL"])
        #expect(throws: FileHistoryError.self) { _ = try FileHistoryStore(path: path, migrations: FileHistoryMigrations.all + [broken]) }
        let store = try FileHistoryStore(path: path)
        #expect(try store.schemaVersion == FileHistoryMigrations.latestVersion)
        // Tabela z nieudanej migracji nie została: kolejna, poprawna migracja 2 może ją utworzyć.
        let fixed = FileHistoryMigration(version: FileHistoryMigrations.latestVersion + 1, statements: ["CREATE TABLE dodatkowa (x INTEGER)"])
        let upgraded = try FileHistoryStore(path: path, migrations: FileHistoryMigrations.all + [fixed])
        #expect(try upgraded.schemaVersion == FileHistoryMigrations.latestVersion + 1)
    }

    @Test func aCorruptFileIsAnErrorNotACrash() throws {
        let path = tempPath()
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("to nie jest baza SQLite, tylko śmieci".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: (any Error).self) { _ = try FileHistoryStore(path: path) }
    }
}

@Suite struct PathMemoryTests {
    private func record(_ path: String, inode: UInt64? = 42, output: Bool = false, seen: TimeInterval = 0) -> PathRecord {
        PathRecord(
            path: path, folderID: folder, fingerprint: FileFingerprint(size: 10, modifiedMicroseconds: 123, entries: nil),
            identity: inode.map { FileIdentity(device: 16_777_232, inode: $0) }, isOutput: output, lastSeen: t0.addingTimeInterval(seen))
    }

    @Test func recordsRoundTripIncludingOptionalParts() throws {
        let store = try memory()
        let full = record("/x/a.pdf")
        try store.remember(full)
        #expect(try store.pathRecord("/x/a.pdf") == full)
        let bare = PathRecord(path: "/x/b", folderID: folder, lastSeen: t0)
        try store.remember(bare)
        #expect(try store.pathRecord("/x/b") == bare)
        let folderRecord = PathRecord(path: "/x/F", folderID: folder, fingerprint: FileFingerprint(size: 5, modifiedMicroseconds: 1, entries: 7), lastSeen: t0)
        try store.remember(folderRecord)
        #expect(try store.pathRecord("/x/F")?.fingerprint?.entries == 7)
        #expect(try store.pathRecord("/x/nie ma") == nil)
    }

    @Test func rememberingTheSamePathUpdatesInPlace() throws {
        let store = try memory()
        try store.remember(record("/x/a", inode: 1, seen: 0))
        try store.remember(record("/x/a", inode: 2, output: true, seen: 100))
        #expect(try store.pathCount() == 1)
        let current = try #require(try store.pathRecord("/x/a"))
        #expect(current.identity?.inode == 2 && current.isOutput && current.lastSeen == t0.addingTimeInterval(100))
    }

    @Test func inodesWithTheHighestBitSurviveTheRoundTrip() throws {
        let store = try memory()
        for inode in [UInt64.max, UInt64(1) << 63, (UInt64(1) << 63) + 1, 0, 1] {
            let path = "/x/inode-\(inode)"
            try store.remember(record(path, inode: inode))
            #expect(try store.pathRecord(path)?.identity?.inode == inode, "\(inode)")
            #expect(try store.pathRecords(for: FileIdentity(device: 16_777_232, inode: inode)).map(\.path).contains(path))
        }
    }

    @Test func identityLookupFindsRenamedFilesAndHardLinks() throws {
        let store = try memory()
        try store.remember(record("/x/a", inode: 7))
        try store.remember(record("/x/b", inode: 7))                                 // twarde dowiązanie
        try store.remember(record("/x/c", inode: 8))
        let found = try store.pathRecords(for: FileIdentity(device: 16_777_232, inode: 7))
        #expect(found.map(\.path) == ["/x/a", "/x/b"])
        #expect(try store.pathRecords(for: FileIdentity(device: 1, inode: 7)).isEmpty)       // inne urządzenie to inny plik
    }

    @Test func movingAPathKeepsItsIdentityAndReplacesAnyExistingTarget() throws {
        let store = try memory()
        try store.remember(record("/x/stara", inode: 5))
        try store.remember(record("/x/nowa", inode: 99))
        #expect(try store.movePath(from: "/x/stara", to: "/x/nowa"))
        #expect(try store.pathRecord("/x/stara") == nil)
        #expect(try store.pathRecord("/x/nowa")?.identity?.inode == 5)
        #expect(try store.pathCount() == 1)
        #expect(try !store.movePath(from: "/x/brak", to: "/x/cokolwiek"))
    }

    @Test func forgettingAndPurgingCleanTheMemory() throws {
        let store = try memory()
        let other = UUID()
        try store.remember(record("/x/a", seen: 0))
        try store.remember(record("/x/b", seen: 1000))
        try store.remember(PathRecord(path: "/y/c", folderID: other, lastSeen: t0))
        #expect(try store.forgetPath("/x/a") && !store.forgetPath("/x/a"))
        #expect(try store.purgePaths(notSeenSince: t0.addingTimeInterval(500)) == 1 && store.pathRecord("/y/c") == nil)   // c ma lastSeen = t0 < granicy
        #expect(try store.pathRecord("/x/b") != nil)
        try store.remember(PathRecord(path: "/y/d", folderID: other, lastSeen: t0.addingTimeInterval(2000)))
        #expect(try store.forgetPaths(inFolder: other) == 1)
        #expect(try store.pathCount() == 1)
    }

    @Test func hostilePathsAreStoredVerbatimAndNeverInterpreted() throws {
        let store = try memory()
        let nasty = ["/x/'; DROP TABLE path_state; --", "/x/\"cudzysłów\"", "/x/żółć 🎉 \u{0301}", "/x/%_ LIKE", "/x/a\nb\tc", "/x/" + String(repeating: "d", count: 5_000)]
        for path in nasty { try store.remember(record(path)) }
        for path in nasty { #expect(try store.pathRecord(path)?.path == path) }
        #expect(try store.pathCount() == nasty.count)                                // tabela nadal istnieje i ma wszystkie wpisy
    }
}

@Suite struct RuleMatchTests {
    private let identity = FileIdentity(device: 1, inode: UInt64.max)

    @Test func theLastMatchDateIsPerRuleAndPerFileIdentity() throws {
        let store = try memory()
        let otherRule = UUID()
        #expect(try store.dateLastMatched(rule: rule, identity: identity) == nil)
        try store.setMatched(rule: rule, identity: identity, at: t0)
        try store.setMatched(rule: otherRule, identity: identity, at: t0.addingTimeInterval(50))
        #expect(try store.dateLastMatched(rule: rule, identity: identity) == t0)
        #expect(try store.dateLastMatched(rule: otherRule, identity: identity) == t0.addingTimeInterval(50))
        #expect(try store.dateLastMatched(rule: rule, identity: FileIdentity(device: 1, inode: 5)) == nil)
        try store.setMatched(rule: rule, identity: identity, at: t0.addingTimeInterval(999))     // nadpisanie, nie duplikat
        #expect(try store.dateLastMatched(rule: rule, identity: identity) == t0.addingTimeInterval(999))
        #expect(try store.forgetMatches(rule: rule) == 1)
        #expect(try store.dateLastMatched(rule: rule, identity: identity) == nil)
        #expect(try store.dateLastMatched(rule: otherRule, identity: identity) != nil)
    }

    @Test func matchesFollowAFileToItsNewIdentity() throws {
        let store = try memory()
        let before = FileIdentity(device: 1, inode: 5), after = FileIdentity(device: 2, inode: 8)
        try store.setMatched(rule: rule, identity: before, at: t0)
        try store.copyMatches(from: before, to: after)
        #expect(try store.dateLastMatched(rule: rule, identity: after) == t0)
    }

    @Test func aRemovedFileTakesItsMatchesAlongUnlessAHardLinkRemains() throws {
        let store = try memory()
        let shared = FileIdentity(device: 7, inode: 99)
        for path in ["/x/a.jpg", "/x/link.jpg"] {
            try store.remember(PathRecord(path: path, folderID: folder, identity: shared, lastSeen: t0))
        }
        try store.setMatched(rule: rule, identity: shared, at: t0)
        #expect(try store.forgetRemovedFile("/x/a.jpg"))
        #expect(try store.dateLastMatched(rule: rule, identity: shared) == t0)              // twarde dowiązanie wciąż istnieje
        #expect(try store.forgetRemovedFile("/x/link.jpg"))
        #expect(try store.dateLastMatched(rule: rule, identity: shared) == nil)             // numer wolny dla nowego pliku (FAT)
    }
}

@Suite struct HistoryJournalTests {
    @Test func entriesRoundTripAndComeBackNewestFirst() throws {
        let store = try memory()
        let identity = FileIdentity(device: 3, inode: UInt64.max - 1)
        let full = entry(10, destination: "/y/ż.pdf", payload: "{\"tags\":[\"a\",\"b\"]}", identity: identity)
        let id = try store.append(full)
        var expected = full
        expected.id = id
        #expect(try store.entry(id: id) == expected)
        let older = try store.append(entry(-100))
        let newest = try store.append(entry(500, source: "/x/z"))
        #expect(try store.entries().map(\.id) == [newest, id, older])
        #expect(try store.entries(limit: 1, offset: 1).map(\.id) == [id])
        #expect(try store.count() == 3)
    }

    @Test func sameTimestampIsOrderedByInsertionNewestFirst() throws {
        let store = try memory()
        let ids = try (0..<5).map { _ in try store.append(entry(0)) }
        #expect(try store.entries().map(\.id) == ids.reversed())
    }

    @Test func nullableFieldsAreNullNotEmptyText() throws {
        let store = try memory()
        let id = try store.append(entry(0, destination: nil, undoable: false))
        let stored = try #require(try store.entry(id: id))
        #expect(stored.destinationPath == nil && stored.message == nil && stored.resultIdentity == nil && stored.undoPayload == nil && !stored.undoable)
    }

    @Test func filtersCombine() throws {
        let store = try memory()
        let batch = UUID(), otherRule = UUID()
        try store.append(entry(1, batch: batch))
        try store.append(entry(2, status: .failed, source: "/x/b", destination: nil, batch: batch))
        try store.append(entry(3, status: .previewed, source: "/x/c", rule: otherRule))
        try store.append(entry(4, source: "/x/d", destination: "/x/a.pdf"))
        #expect(try store.count(HistoryFilter(batchID: batch)) == 2)
        #expect(try store.count(HistoryFilter(ruleID: otherRule)) == 1)
        #expect(try store.count(HistoryFilter(status: .failed)) == 1)
        #expect(try store.count(HistoryFilter(path: "/x/a.pdf")) == 2)               // źródło albo cel
        #expect(try store.count(HistoryFilter(folderID: folder)) == 4)
        #expect(try store.count(HistoryFilter(folderID: UUID())) == 0)
        #expect(try store.count(HistoryFilter(since: t0.addingTimeInterval(2), until: t0.addingTimeInterval(4))) == 2)   // [since, until)
        #expect(try store.batch(batch).map(\.sourcePath) == ["/x/b", "/x/a.pdf"])    // od najnowszego: kolejność cofania
    }

    @Test func undoWorksOnlyOnceAndOnlyForAppliedUndoableEntries() throws {
        let store = try memory()
        let applied = try store.append(entry(0))
        let skipped = try store.append(entry(1, status: .skipped))
        let notUndoable = try store.append(entry(2, undoable: false))
        #expect(try store.markUndone(id: applied, message: "cofnięto"))
        #expect(try !store.markUndone(id: applied))                                  // drugi raz nic nie robi
        #expect(try !store.markUndone(id: skipped) && !store.markUndone(id: notUndoable) && !store.markUndone(id: 9_999))
        let stored = try #require(try store.entry(id: applied))
        #expect(stored.status == .undone && !stored.undoable && stored.message == "cofnięto")
        let kept = try store.append(entry(3, status: .applied, undoable: true))
        _ = try store.markUndone(id: kept)
        #expect(try store.entry(id: kept)?.message == nil)                           // bez nowego komunikatu zostaje stary (tu: brak)
    }

    @Test func retentionDeletesByAgeAndByCount() throws {
        let store = try memory()
        for i in 0..<10 { try store.append(entry(Double(i) * 100)) }
        #expect(try store.purgeHistory(olderThan: t0.addingTimeInterval(250)) == 3)       // 0, 100, 200
        #expect(try store.count() == 7)
        #expect(try store.pruneHistory(keepingNewest: 4) == 3)
        #expect(try store.entries().map { $0.timestamp.timeIntervalSince(t0) } == [900, 800, 700, 600])
        #expect(try store.pruneHistory(keepingNewest: 100) == 0)
        #expect(try store.clearHistory() == 4 && store.count() == 0)
    }

    @Test func timestampsAreUTCFixedWidthSoTextOrderIsChronological() {
        let samples = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_800_000_000.5), Date(timeIntervalSince1970: 4_102_444_800.123)]
        let texts = samples.map(FileHistoryDates.format)
        #expect(texts == texts.sorted())
        #expect(Set(texts.map(\.count)).count == 1)                                  // stała szerokość
        #expect(texts.allSatisfy { $0.hasSuffix("Z") })
        #expect(texts[1] == "2027-01-15T08:00:00.500Z")
        for (date, text) in zip(samples, texts) { #expect(abs(FileHistoryDates.parse(text)!.timeIntervalSince(date)) < 0.001) }
    }

    @Test func manyThreadsCanWriteAndReadAtTheSameTimeWithoutCorruption() async throws {
        let store = try memory()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<50 {
                        try store.append(entry(Double(worker * 1000 + i), source: "/x/\(worker)-\(i)"))
                        _ = try store.entries(limit: 5)
                        try store.remember(PathRecord(path: "/p/\(worker)-\(i)", folderID: folder, lastSeen: t0))
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try store.count() == 400 && store.pathCount() == 400)
    }
}

@Suite struct FileIdentityTests {
    @Test func identityOfARealFileIsStableAcrossRenames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt")
        try Data("x".utf8).write(to: a)
        let before = try #require(FileIdentity.of(path: a.path))
        try FileManager.default.moveItem(at: a, to: b)
        #expect(FileIdentity.of(path: b.path) == before)
        #expect(FileIdentity.of(path: a.path) == nil)
        let other = dir.appendingPathComponent("c.txt")
        try Data("y".utf8).write(to: other)
        #expect(FileIdentity.of(path: other.path) != before)
    }
}

@Suite struct VolumeIdentityStabilityTests {
    private func tempFile() throws -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vol-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        return (dir, file)
    }

    /// Regresja: `st_dev` tego samego dysku zmienia się po restarcie systemu (16777232 → 16777230…), więc dopasowania reguł zapisane
    /// pod starym numerem znikały i wszystkie stare pliki wyglądały na nowe (reguła „Open DMG” otworzyła wszystkie obrazy po restarcie).
    @Test func deviceComesFromTheVolumeUUIDNotFromTheBootDependentNumber() throws {
        let (dir, file) = try tempFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let uuid = try #require(try file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
        let identity = try #require(FileIdentity.of(path: file.path))
        var status = stat()
        #expect(lstat(file.path, &status) == 0)
        #expect(identity.device == VolumeIdentifier.stableID(forVolumeUUID: uuid))
        #expect(identity.device != Int64(status.st_dev))
        #expect(VolumeIdentifier.stableID(forVolumeUUID: uuid) == VolumeIdentifier.stableID(forVolumeUUID: uuid))
        #expect(VolumeIdentifier.stableID(forVolumeUUID: uuid) != VolumeIdentifier.stableID(forVolumeUUID: UUID().uuidString))
    }

    @Test func reopeningAnOlderDatabaseRekeysTheRawDeviceOfMountedVolumes() throws {
        let (dir, file) = try tempFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        var status = stat()
        #expect(lstat(file.path, &status) == 0)
        let legacy = FileIdentity(device: Int64(status.st_dev), inode: UInt64(status.st_ino))
        let rule = UUID(), at = Date(timeIntervalSince1970: 1_700_000_000)
        let dbPath = dir.appendingPathComponent("h.sqlite").path
        do {
            let old = try FileHistoryStore(path: dbPath, migrations: FileHistoryMigrations.all.filter { $0.version <= 2 })
            try old.setMatched(rule: rule, identity: legacy, at: at)
        }
        let reopened = try FileHistoryStore(path: dbPath)
        let current = try #require(FileIdentity.of(path: file.path))
        #expect(try reopened.dateLastMatched(rule: rule, identity: current) == at)
    }
}

@Suite struct RuleCheckLogTests {
    private func check(_ rule: UUID, _ path: String, _ outcome: RuleCheckOutcome, mtime: Double = 100, at: Double = 1_000, folder: UUID = UUID(uuid: (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1))) -> RuleCheck {
        RuleCheck(timestamp: Date(timeIntervalSince1970: at), folderID: folder, ruleID: rule, ruleName: "R", path: path, modified: Date(timeIntervalSince1970: mtime), outcome: outcome)
    }

    @Test func oneRowPerRuleAndFileVersionAndTheNewestOutcomeWins() throws {
        let store = try FileHistoryStore(path: ":memory:")
        let rule = UUID()
        try store.recordCheck(check(rule, "/x/a.txt", .notMatched))
        try store.recordCheck(check(rule, "/x/a.txt", .notMatched, at: 2_000))                    // ten sam plik, ta sama wersja: bez nowego wiersza
        try store.recordCheck(check(rule, "/x/a.txt", .matched, at: 3_000))                       // wynik się zmienił (np. po zmianie reguły)
        try store.recordCheck(check(rule, "/x/a.txt", .notMatched, mtime: 200, at: 4_000))        // nowa wersja pliku: nowy wiersz
        let all = try store.checks()
        #expect(all.count == 2 && all[0].outcome == .notMatched && all[0].modified == Date(timeIntervalSince1970: 200) && all[1].outcome == .matched)
    }

    @Test func checksFilterByFolderAndOutcomeNewestFirstAndClear() throws {
        let store = try FileHistoryStore(path: ":memory:")
        let rule = UUID(), other = UUID(), f2 = UUID()
        try store.recordCheck(check(rule, "/a", .matched, at: 1))
        try store.recordCheck(check(rule, "/b", .unknown, at: 2))
        try store.recordCheck(check(other, "/c", .matched, at: 3, folder: f2))
        #expect(try store.checks().map(\.path) == ["/c", "/b", "/a"])
        let folder = UUID(uuid: (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1))
        #expect(try store.checks(folderID: folder).map(\.path) == ["/b", "/a"])
        #expect(try store.checks(folderID: folder, outcome: .unknown).map(\.path) == ["/b"])
        #expect(try store.clearChecks(folderID: folder) == 2 && (try store.checks().count) == 1)
    }

    @Test func theProcessorLogsEveryEvaluatedRuleWithItsVerdict() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        Thread.sleep(forTimeInterval: 0.05)                    // data dopasowania jest zapisywana z dokładnością do ms: plik musi być starszy
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history, contents: NoContents())
        let miss = FileRule(name: "Pudło", conditions: .leaf(Condition(.fileExtension, .equals, .text("pdf"))), actions: [.addTags(["a"])])
        let unknown = FileRule(name: "Nieznane", conditions: .leaf(Condition(.contents, .contains, .text("x"))), actions: [.addTags(["b"])])
        let hit = FileRule(name: "Trafienie", conditions: .leaf(Condition(.fileExtension, .equals, .text("txt"))), actions: [.addTags(["c"])])
        let never = FileRule(name: "Po trafieniu", conditions: .always, actions: [.addTags(["d"])])
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [miss, unknown, hit, never])
        var reserved = Set<String>()
        _ = processor.process(path: file, in: folder, dryRun: false, reserved: &reserved)
        let byRule = Dictionary(uniqueKeysWithValues: try history.checks(folderID: folder.id).map { ($0.ruleName, $0.outcome) })
        #expect(byRule == ["Pudło": .notMatched, "Nieznane": .unknown, "Trafienie": .matched])        // reguła po trafieniu nie była oceniana: brak wpisu
        var again = Set<String>()
        _ = processor.process(path: file, in: folder, dryRun: false, reserved: &again)                  // drugi przebieg niezmienionego pliku
        #expect(try history.checks(folderID: folder.id).count == 3)
        #expect(try history.checks(folderID: folder.id, outcome: .alreadyApplied).count == 1 && (try history.checks(folderID: folder.id, outcome: .matched)).isEmpty)
    }
}


private struct NoContents: ContentExtracting {
    func text(at path: String, snapshot: FileSnapshot) -> String? { nil }
}

@Suite struct HistorySnapshotTests {
    @Test func aSnapshotIsAFullIndependentCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = try FileHistoryStore(path: directory.appendingPathComponent("h.sqlite").path)
        let identity = FileIdentity(device: 3, inode: 4), rule = UUID()
        try live.setMatched(rule: rule, identity: identity, at: Date(timeIntervalSince1970: 1_000))
        let copyPath = directory.appendingPathComponent("copy.sqlite").path
        try live.writeSnapshot(to: copyPath)
        let copy = try FileHistoryStore(path: copyPath)
        #expect(try copy.dateLastMatched(rule: rule, identity: identity) == Date(timeIntervalSince1970: 1_000))
        try copy.setMatched(rule: rule, identity: identity, at: Date(timeIntervalSince1970: 2_000))
        #expect(try live.dateLastMatched(rule: rule, identity: identity) == Date(timeIntervalSince1970: 1_000))
    }
}
