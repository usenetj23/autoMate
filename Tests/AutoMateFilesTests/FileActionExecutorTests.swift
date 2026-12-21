import Foundation
import Testing
@testable import AutoMateFiles

private let folderID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private final class Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("exec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func path(_ name: String) -> String { root.appendingPathComponent(name).path }
    @discardableResult
    func file(_ name: String, _ content: String = "treść") throws -> String {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url.path
    }
    func read(_ name: String) -> String? { try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

/// Operacje prawdziwe, ale z podmienialnymi awariami i Koszem, który niczego nie rusza (test nie może zaśmiecać prawdziwego Kosza).
private final class TestOperations: FileOperating, @unchecked Sendable {
    let live = LiveFileOperations()
    private let lock = NSLock()
    var failMoveTo: Set<String> = []
    var failOnce = false
    var trashed: [String] = []
    var hideFromExists: Set<String> = []
    func exists(_ path: String) -> Bool { lock.withLock { hideFromExists.contains(path) ? false : live.exists(path) } }
    func createDirectory(_ path: String) throws { try live.createDirectory(path) }
    func move(_ source: String, to destination: String) throws {
        if lock.withLock({ failMoveTo.contains(destination) }) {
            lock.withLock { if failOnce { failMoveTo.remove(destination) } }
            throw CocoaError(.fileWriteNoPermission)
        }
        try live.move(source, to: destination)
    }
    func copy(_ source: String, to destination: String) throws { try live.copy(source, to: destination) }
    func deletePermanently(_ path: String) throws { try live.deletePermanently(path) }
    /// Ustawiony: Kosz naprawdę przenosi plik do tego folderu (test przywracania).
    var trashFolder: String?
    func trash(_ path: String) throws -> String {
        lock.withLock { trashed.append(path) }
        guard let trashFolder else { return "/Users/x/.Trash/" + (path as NSString).lastPathComponent }
        let target = trashFolder + "/" + (path as NSString).lastPathComponent
        try live.createDirectory(trashFolder)
        try live.move(path, to: target)
        return target
    }
    func tags(at path: String) -> [String] { live.tags(at: path) }
    func setTags(_ tags: [String], at path: String) throws { try live.setTags(tags, at: path) }
    func colorLabel(at path: String) -> Int { live.colorLabel(at: path) }
    func setColorLabel(_ label: Int, at path: String) throws { try live.setColorLabel(label, at: path) }
    func identity(of path: String) -> FileIdentity? { live.identity(of: path) }
    func isEmptyDirectory(_ path: String) -> Bool { live.isEmptyDirectory(path) }
    func removeEmptyDirectory(_ path: String) throws { try live.removeEmptyDirectory(path) }
}

private final class RecordingRunner: FileProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(String, [String])] = []
    var result = FileProcessResult(status: 0, output: "", timedOut: false)
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        lock.withLock { calls.append((executable, arguments)) }
        return result
    }
}

private struct Rig {
    let box: Sandbox
    let history: FileHistoryStore
    let operations: TestOperations
    let executor: FileActionExecutor
    let runner: RecordingRunner

    init(real runner: (any FileProcessRunning)? = nil) throws {
        box = try Sandbox()
        history = try FileHistoryStore(path: ":memory:")
        operations = TestOperations()
        self.runner = RecordingRunner()
        executor = FileActionExecutor(operations: operations, runner: runner ?? self.runner, history: history, now: { t0 }, trashHome: box.root.path)
    }

    var planner: FilePlanner {
        FilePlanner(exists: { [operations] in operations.exists($0) }, renderer: PatternRenderer(calendar: .current, locale: Locale(identifier: "pl_PL")),
                    trashHome: box.root.path)
    }

    func snapshot(_ path: String) throws -> FileSnapshot { try SystemFileAttributes().read(path: path) }

    func run(_ actions: [FileAction], on path: String, dryRun: Bool = false, ruleID: UUID = UUID()) throws -> [ActionOutcome] {
        let rule = FileRule(id: ruleID, name: "R", actions: actions)
        var reserved = Set<String>()
        let plan = planner.plan(rule, for: try snapshot(path), now: t0, reserved: &reserved)
        return executor.execute(plan, rule: rule, folderID: folderID, dryRun: dryRun)
    }
}

@Suite struct MoveCopyRenameExecutionTests {
    @Test func movingKeepsContentAndIdentityCreatesFoldersAndLogsIt() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "ważne")
        let identity = try #require(FileIdentity.of(path: source))
        let outcomes = try rig.run([.move(destination: FilePattern(rig.box.path("archiwum/2026")), conflict: .number)], on: source)
        #expect(outcomes[0].status == .applied)
        #expect(rig.box.read("archiwum/2026/a.pdf") == "ważne" && !rig.box.exists("in/a.pdf"))
        #expect(FileIdentity.of(path: rig.box.path("archiwum/2026/a.pdf")) == identity)               // ten sam plik, nie kopia
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.status == .applied && entry.undoable && entry.action == "move")
        #expect(entry.sourcePath == source && entry.destinationPath == rig.box.path("archiwum/2026/a.pdf"))
        #expect(entry.resultIdentity == identity && entry.folderID == folderID)
        #expect(try rig.history.pathRecord(rig.box.path("archiwum/2026/a.pdf"))?.isOutput == false)   // ten sam plik: chroni go „reguła raz na plik”
    }

    @Test func aCollisionNeverOverwritesAndIsNumbered() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.box.file("cel/a.pdf", "ISTNIEJĄCY")
        let source = try rig.box.file("in/a.pdf", "NOWY")
        let outcomes = try rig.run([.move(destination: FilePattern(rig.box.path("cel")), conflict: .number)], on: source)
        #expect(outcomes[0].status == .applied)
        #expect(rig.box.read("cel/a.pdf") == "ISTNIEJĄCY" && rig.box.read("cel/a 2.pdf") == "NOWY")
    }

    @Test func aTargetThatAppearsAfterPlanningIsAFailureNotAnOverwrite() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "NOWY")
        let rule = FileRule(name: "R", actions: [.move(destination: FilePattern(rig.box.path("cel")), conflict: .number), .addTags(["x"])])
        var reserved = Set<String>()
        let plan = rig.planner.plan(rule, for: try rig.snapshot(source), now: t0, reserved: &reserved)
        try rig.box.file("cel/a.pdf", "WYŚCIG")                                                    // ktoś był szybszy
        let outcomes = rig.executor.execute(plan, rule: rule, folderID: folderID, dryRun: false)
        #expect(outcomes[0].status == .failed && outcomes[0].message?.contains("nic nie nadpisano") == true)
        #expect(rig.box.read("cel/a.pdf") == "WYŚCIG" && rig.box.read("in/a.pdf") == "NOWY")      // oba pliki całe
        #expect(outcomes[1].status == nil)                                                         // reszta reguły nie wykonana
        #expect(try rig.history.entries().map(\.status) == [.failed])
    }

    @Test func aFailureInTheMiddleStopsTheRuleAndKeepsEarlierStepsLogged() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        rig.operations.failMoveTo = [rig.box.path("in/nowa.pdf")]
        let outcomes = try rig.run([.addTags(["pierwszy"]), .rename(pattern: FilePattern("nowa.pdf"), conflict: .number), .setColorLabel(ColorLabel(4))], on: source)
        #expect(outcomes.map(\.status) == [.applied, .failed, nil])
        #expect(rig.operations.tags(at: source) == ["pierwszy"] && rig.operations.colorLabel(at: source) == 0)
        #expect(try rig.history.entries().map(\.status) == [.failed, .applied])                    // od najnowszego
    }

    @Test func aFailedReplaceBringsTheOldFileBackFromTheTrash() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        rig.operations.trashFolder = rig.box.path("kosz")
        let source = try rig.box.file("in/a.pdf", "NOWY")
        try rig.box.file("cel/a.pdf", "STARY")
        rig.operations.failMoveTo = [rig.box.path("cel/a.pdf")]
        rig.operations.failOnce = true
        let outcomes = try rig.run([.move(destination: FilePattern(rig.box.path("cel")), conflict: .replace)], on: source)
        #expect(outcomes[0].status == .failed)
        #expect(rig.box.read("cel/a.pdf") == "STARY" && rig.box.read("in/a.pdf") == "NOWY")        // cel nie został pusty
        #expect(!rig.box.exists("kosz/a.pdf"))
    }

    @Test func copyLeavesTheOriginalAndIsNotUndoable() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "dane")
        let outcomes = try rig.run([.copy(destination: FilePattern(rig.box.path("kopie")), conflict: .number)], on: source)
        #expect(outcomes[0].status == .applied)
        #expect(rig.box.read("in/a.pdf") == "dane" && rig.box.read("kopie/a.pdf") == "dane")
        #expect(FileIdentity.of(path: rig.box.path("kopie/a.pdf")) != FileIdentity.of(path: source))
        #expect(try rig.history.entries()[0].undoable == false)
    }

    @Test func renameWorksInPlaceAndMovesTheRememberedPathAlong() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        let identity = try #require(FileIdentity.of(path: source))
        try rig.history.remember(PathRecord(path: source, folderID: folderID, identity: identity, lastSeen: t0))
        let outcomes = try rig.run([.rename(pattern: FilePattern("zmieniona.pdf"), conflict: .number)], on: source)
        #expect(outcomes[0].status == .applied && rig.box.exists("in/zmieniona.pdf") && !rig.box.exists("in/a.pdf"))
        #expect(try rig.history.pathRecord(source) == nil)
        #expect(try rig.history.pathRecord(rig.box.path("in/zmieniona.pdf"))?.identity == identity)   // ta sama tożsamość pod nową nazwą
    }

    @Test func aFileThatVanishedBeforeTheActionFailsCleanly() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        let rule = FileRule(name: "R", actions: [.rename(pattern: FilePattern("b.pdf"), conflict: .number)])
        var reserved = Set<String>()
        let plan = rig.planner.plan(rule, for: try rig.snapshot(source), now: t0, reserved: &reserved)
        try FileManager.default.removeItem(atPath: source)
        let outcomes = rig.executor.execute(plan, rule: rule, folderID: folderID, dryRun: false)
        #expect(outcomes[0].status == .failed && outcomes[0].message?.contains("zniknął") == true)
    }
}

@Suite struct MetadataAndOtherExecutionTests {
    @Test func tagsAndLabelAreAppliedWithUndoPayloads() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("a.pdf")
        try rig.operations.setTags(["Stary"], at: source)
        let outcomes = try rig.run([.addTags(["Nowy", "stary"]), .setColorLabel(ColorLabel(5)), .removeTags(["Stary"])], on: source)
        #expect(outcomes.map(\.status) == [.applied, .applied, .applied])
        #expect(rig.operations.tags(at: source) == ["Nowy"] && rig.operations.colorLabel(at: source) == 5)
        let entries = try rig.history.entries()
        let decoded = try entries.map { try JSONDecoder().decode(UndoPayload.self, from: Data(try #require($0.undoPayload).utf8)) }
        #expect(decoded.map(\.previousTags) == [["Stary", "Nowy"], nil, ["Stary"]])                // od najnowszego
        #expect(decoded.map(\.previousLabel) == [nil, 0, nil])
        #expect(entries.allSatisfy { $0.undoable })
    }

    @Test func changingTagsNeverDropsTheColorLabel() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("a.pdf")
        try rig.operations.setColorLabel(5, at: source)
        try rig.operations.setTags(["A"], at: source)
        #expect(rig.operations.colorLabel(at: source) == 5)                                       // bez poprawki macOS zerowałby etykietę
        _ = try rig.run([.addTags(["B"]), .removeTags(["A"])], on: source)
        #expect(rig.operations.tags(at: source) == ["B"] && rig.operations.colorLabel(at: source) == 5)
    }

    @Test func noChangeLeavesNoTraceInTheJournal() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("a.pdf")
        try rig.operations.setTags(["x"], at: source)
        let outcomes = try rig.run([.addTags(["x"]), .setColorLabel(ColorLabel(0)), .removeTags(["nie ma"])], on: source)
        #expect(outcomes.map(\.status) == [nil, nil, nil])
        #expect(try rig.history.count() == 0)
    }

    @Test func trashGoesThroughTheTrashApiNotDeletionAndLogsTheTrashPath() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("a.pdf")
        let outcomes = try rig.run([.trash], on: source)
        #expect(outcomes[0].status == .applied && rig.operations.trashed == [source])
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.destinationPath == "/Users/x/.Trash/a.pdf" && entry.undoable)
    }

    @Test func openRunsTheSystemOpenCommandWithoutAShell() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("zły; rm -rf ~ $(x).pdf")
        _ = try rig.run([.open(.bundleIdentifier("com.apple.Preview")), .open(.defaultApp)], on: source)
        #expect(rig.runner.calls.count == 2)
        #expect(rig.runner.calls[0].0 == "/usr/bin/open" && rig.runner.calls[0].1 == ["-b", "com.apple.Preview", source])
        #expect(rig.runner.calls[1].1 == [source])                                                // nazwa pliku jako jeden argument
        rig.runner.result = FileProcessResult(status: 1, output: "brak aplikacji", timedOut: false)
        let failed = try rig.run([.open(.defaultApp)], on: source)
        #expect(failed[0].status == .failed && failed[0].message?.contains("brak aplikacji") == true)
    }

    @Test func dryRunChangesNothingAndLogsPreviews() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        let outcomes = try rig.run([.addTags(["x"]), .rename(pattern: FilePattern("b.pdf"), conflict: .number), .trash], on: source, dryRun: true)
        #expect(outcomes.map(\.status) == [.previewed, .previewed, .previewed])
        #expect(rig.box.exists("in/a.pdf") && !rig.box.exists("in/b.pdf") && rig.operations.tags(at: source).isEmpty && rig.operations.trashed.isEmpty)
        #expect(try rig.history.entries().allSatisfy { $0.status == .previewed && !$0.undoable })
        #expect(try rig.history.pathCount() == 0)                                                 // podgląd nie zostawia też śladu w pamięci ścieżek
    }

    @Test func skippedAndBlockedStepsAreLoggedWithTheirReason() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        try rig.box.file("cel/a.pdf")
        let skipped = try rig.run([.move(destination: FilePattern(rig.box.path("cel")), conflict: .skip), .trash], on: source)
        #expect(skipped.map(\.status) == [.skipped, nil])
        #expect(rig.box.exists("in/a.pdf") && rig.operations.trashed.isEmpty)
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.status == .skipped && entry.message?.contains("jest już") == true)
        let blocked = try rig.run([.unarchive(destination: nil)], on: source)
        #expect(blocked[0].status == .skipped && blocked[0].message == "To nie jest archiwum.")
    }
}

@Suite struct UnarchiveExecutionTests {
    private func makeZip(_ box: Sandbox, entries: [String: String]) throws -> String {
        let script = """
        import zipfile, sys
        with zipfile.ZipFile(sys.argv[1], "w") as z:
            for name, data in [(sys.argv[i], sys.argv[i+1]) for i in range(2, len(sys.argv), 2)]:
                z.writestr(name, data)
        """
        let scriptPath = box.path("make.py")
        try Data(script.utf8).write(to: URL(fileURLWithPath: scriptPath))
        let archive = box.path("in/paczka.zip")
        try FileManager.default.createDirectory(atPath: box.path("in"), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", scriptPath, archive] + entries.flatMap { [$0.key, $0.value] }
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "python3 nie zrobił zipa")
        return archive
    }

    @Test func extractsIntoAFolderNamedAfterTheArchiveAndKeepsTheArchive() throws {
        let rig = try Rig(real: SystemFileProcessRunner()); defer { rig.box.cleanup() }
        let archive = try makeZip(rig.box, entries: ["a.txt": "A", "sub/b.txt": "B"])
        let outcomes = try rig.run([.unarchive(destination: nil)], on: archive)
        #expect(outcomes[0].status == .applied)
        #expect(rig.box.read("in/paczka/a.txt") == "A" && rig.box.read("in/paczka/sub/b.txt") == "B" && rig.box.exists("in/paczka.zip"))
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.destinationPath == rig.box.path("in/paczka") && entry.undoable && entry.resultIdentity != nil)
        // Drugi raz: folder już jest, więc powstaje „paczka 2” (nic nie jest mieszane ani nadpisywane).
        let again = try rig.run([.unarchive(destination: nil)], on: archive)
        #expect(again[0].status == .applied && rig.box.read("in/paczka 2/a.txt") == "A")
    }

    @Test func pathsEscapingTheTargetAreRefused() throws {
        let rig = try Rig(real: SystemFileProcessRunner()); defer { rig.box.cleanup() }
        let archive = try makeZip(rig.box, entries: ["../ucieczka.txt": "ZŁO", "ok.txt": "OK"])
        _ = try rig.run([.unarchive(destination: nil)], on: archive)
        #expect(!rig.box.exists("ucieczka.txt") && !rig.box.exists("in/ucieczka.txt"))            // nic poza folderem docelowym
        #expect(!FileManager.default.fileExists(atPath: (rig.box.root.deletingLastPathComponent().appendingPathComponent("ucieczka.txt")).path))
    }

    @Test func aCorruptArchiveFailsAndLeavesNoEmptyFolderBehind() throws {
        let rig = try Rig(real: SystemFileProcessRunner()); defer { rig.box.cleanup() }
        let archive = try rig.box.file("in/zepsuta.zip", "to nie jest zip")
        let outcomes = try rig.run([.unarchive(destination: nil), .trash], on: archive)
        #expect(outcomes[0].status == .failed && outcomes[0].message?.contains("nie powiodło") == true)
        #expect(!rig.box.exists("in/zepsuta") && rig.box.exists("in/zepsuta.zip"))                // zostaje archiwum, nie ma pustego folderu
        #expect(outcomes[1].status == nil && rig.operations.trashed.isEmpty)
    }
}

@Suite struct ProcessRunnerTests {
    @Test func capturesOutputAndStatus() throws {
        let ok = try SystemFileProcessRunner().run("/bin/echo", ["cześć", "$(nie powłoka)"], timeout: 5)
        #expect(ok.status == 0 && ok.output == "cześć $(nie powłoka)\n" && !ok.timedOut)
        let bad = try SystemFileProcessRunner().run("/bin/sh", ["-c", "echo błąd >&2; exit 3"], timeout: 5)
        #expect(bad.status == 3 && bad.output.contains("błąd"))
    }

    @Test func aHangingProcessIsKilledAfterTheTimeout() throws {
        let start = Date()
        let result = try SystemFileProcessRunner().run("/bin/sleep", ["30"], timeout: 0.3)
        #expect(result.timedOut && result.status == -1)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func aMissingExecutableThrows() {
        #expect(throws: (any Error).self) { try SystemFileProcessRunner().run("/nie/ma/takiego", [], timeout: 1) }
    }

    @Test func largeOutputDoesNotDeadlockThePipe() throws {
        let result = try SystemFileProcessRunner().run("/usr/bin/yes", ["x"], timeout: 0.5)             // nieskończone wyjście do potoku
        #expect(result.timedOut && result.output.count > 60_000 && result.output.utf8.count <= SystemFileProcessRunner.maxOutputBytes)   // wyjście jest ograniczone, a proces nie zawisł
    }
}

@Suite struct DeleteFromTrashTests {
    @Test func trashLocationRecognisesItemsInsideTheTrashOnly() {
        func inTrash(_ path: String) -> Bool { TrashLocation.contains(path, home: "/Users/x") }
        #expect(inTrash("/Users/x/.Trash/a.pdf"))
        #expect(inTrash("/Users/x/.Trash/dir/a.pdf"))
        #expect(inTrash("/Volumes/D/.Trashes/501/a.pdf"))
        #expect(inTrash("/.Trashes/501/a.pdf"))
        #expect(!inTrash("/Users/x/.Trash"))
        #expect(!inTrash("/Volumes/D/.Trashes/501"))
        #expect(!inTrash("/Users/x/Documents/a.pdf"))
        #expect(!inTrash("/Users/x/.Trash/../Documents/a.pdf"))              // standaryzacja usuwa „..”
        #expect(!inTrash("/Users/x/Trash/a.pdf"))
        // katalog o nazwie `.Trash` gdzie indziej to zwykły folder (np. w projekcie albo w kopii zapasowej cudzego katalogu domowego)
        #expect(!inTrash("/Users/x/projekt/.Trash/a.pdf"))
        #expect(!inTrash("/Users/y/.Trash/a.pdf"))
        #expect(!inTrash("/Volumes/D/kopia/.Trashes/501/a.pdf"))
    }

    @Test func outsideTheTrashThePlanIsBlockedAndNothingIsDeleted() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        let outcomes = try rig.run([.deleteFromTrash], on: source)
        if case .blocked = outcomes.first?.planned.status {} else { Issue.record("powinno być zablokowane: \(outcomes)") }
        #expect(rig.box.exists("in/a.pdf"))
    }

    @Test func insideTheTrashTheItemIsRemovedForGoodAndJournalledAsNotUndoable() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file(".Trash/stare.pdf")
        let outcomes = try rig.run([.deleteFromTrash], on: source)
        #expect(outcomes[0].status == .applied && !rig.box.exists(".Trash/stare.pdf"))
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.action == "deleteFromTrash" && !entry.undoable)
    }

    @Test func aPreviewDeletesNothing() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file(".Trash/stare.pdf")
        _ = try rig.run([.deleteFromTrash], on: source, dryRun: true)
        #expect(rig.box.exists(".Trash/stare.pdf"))
    }

    @Test func aSymlinkedParentCannotSmuggleADeletionOutOfTheTrash() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let precious = try rig.box.file("ważne/a.pdf")
        try FileManager.default.createDirectory(atPath: rig.box.path(".Trash"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: rig.box.path(".Trash/link"), withDestinationPath: rig.box.path("ważne"))
        _ = try rig.run([.deleteFromTrash], on: rig.box.path(".Trash/link/a.pdf"))
        #expect(FileManager.default.fileExists(atPath: precious))
    }

    @Test func theYAMLRoundTripKeepsTheAction() throws {
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "Kosz", actions: [.deleteFromTrash])])])
        let again = try FileRuleFile.parse(yaml: FileRuleFile.encode(set))
        #expect(again.folders[0].rules[0].actions == [.deleteFromTrash])
    }
}
