import Foundation
import Testing
@testable import AutoMateFiles

private final class RecordingRunner: FileProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(String, [String])] = []
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        lock.withLock { calls.append((executable, arguments)) }
        // `ditto` ma coś utworzyć, żeby test archiwum widział wynik
        if executable == "/usr/bin/ditto", let last = arguments.last { FileManager.default.createFile(atPath: last, contents: Data("zip".utf8)) }
        return FileProcessResult(status: 0, output: "", timedOut: false)
    }
}

private struct FailingRunner: FileProcessRunning {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        FileProcessResult(status: 1, output: "błąd", timedOut: false)
    }
}

@Suite struct SystemActionsTests {
    private func run(_ actions: [SystemAction], files: [String: String] = ["in/a.txt": "treść"], on name: String = "in/a.txt") throws -> (FSBox, RecordingRunner, [ActionOutcome]) {
        let box = try FSBox()
        for (n, c) in files { try box.file(n, c) }
        let history = try FileHistoryStore(path: ":memory:")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let runner = RecordingRunner()
        let executor = FileActionExecutor(operations: ops, runner: runner, history: history)
        let rule = FileRule(name: "R", actions: actions.map { .system($0) })
        let planner = FilePlanner(exists: { ops.exists($0) })
        var reserved = Set<String>()
        let snapshot = try SystemFileAttributes().read(path: box.path(name))
        let plan = planner.plan(rule, for: snapshot, now: Date(), reserved: &reserved)
        return (box, runner, executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false))
    }

    @Test func commentLockAndExtensionAreAppliedToTheRealFile() throws {
        let (box, _, outcomes) = try run([.addComment("do sprawdzenia"), .setExtensionHidden(true), .setLocked(true)])
        defer { _ = try? run; try? (URL(fileURLWithPath: box.path("in/a.txt")) as NSURL).setResourceValue(false, forKey: .isUserImmutableKey); box.cleanup() }
        #expect(outcomes.allSatisfy { $0.status == .applied }, "\(outcomes.map { $0.message ?? "" })")
        let snapshot = try SystemFileAttributes().read(path: box.path("in/a.txt"))
        #expect(snapshot.comment == "do sprawdzenia" && snapshot.isLocked)
    }

    @Test func aLockedFileRefusesFurtherMutatingSystemActions() throws {
        let (box, _, outcomes) = try run([.setLocked(true), .addComment("x")])
        defer { try? (URL(fileURLWithPath: box.path("in/a.txt")) as NSURL).setResourceValue(false, forKey: .isUserImmutableKey); box.cleanup() }
        #expect(outcomes[0].status == .applied)
        if case .blocked = outcomes[1].planned.status {} else { Issue.record("zablokowany plik nie przyjmuje komentarza: \(outcomes[1].planned.status)") }
    }

    @Test func anUnlockActionWorksOnALockedFile() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        try (URL(fileURLWithPath: file) as NSURL).setResourceValue(true, forKey: .isUserImmutableKey)
        defer { try? (URL(fileURLWithPath: file) as NSURL).setResourceValue(false, forKey: .isUserImmutableKey) }
        var reserved = Set<String>()
        let planned = FilePlanner(exists: { _ in false }).plan(FileRule(name: "R", actions: [.system(.setLocked(false))]), for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        #expect(planned[0].status == .willRun)
    }

    /// Plan bywa nieaktualny: między planem a wykonaniem ktoś zapisał plik pod nazwą archiwum albo aliasu. Ten plik nie może
    /// zostać nadpisany ani skasowany (wcześniej nieudane `ditto` usuwało cel, czyli cudzy plik).
    @Test(arguments: [SystemAction.archive, .makeAlias(destination: nil)])
    func aTargetThatAppearedAfterPlanningIsNeverOverwrittenOrRemoved(action: SystemAction) throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt", "x")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let executor = FileActionExecutor(operations: ops, runner: FailingRunner(), history: try FileHistoryStore(path: ":memory:"))
        let rule = FileRule(name: "R", actions: [.system(action)])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        let target = try #require(plan[0].destination)
        try Data("cudzy".utf8).write(to: URL(fileURLWithPath: target))
        let outcomes = executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false)
        #expect(outcomes[0].status == .failed)
        #expect((try? String(contentsOfFile: target, encoding: .utf8)) == "cudzy")
    }

    @Test func archiveUsesDittoWithoutAShellAndNumbersTheTarget() throws {
        let (box, runner, outcomes) = try run([.archive], files: ["in/a.txt": "x", "in/a.zip": "stary"])
        defer { box.cleanup() }
        #expect(outcomes[0].status == .applied)
        let call = try #require(runner.calls.first)
        #expect(call.0 == "/usr/bin/ditto" && call.1.first == "-c" && call.1.last == box.path("in/a 2.zip"))
        #expect(box.read("in/a.zip") == "stary")                                               // istniejące archiwum nietknięte
    }

    @Test func anAliasIsCreatedNextToTheFileAndTheOriginalStays() throws {
        let (box, _, outcomes) = try run([.makeAlias(destination: nil)])
        defer { box.cleanup() }
        #expect(outcomes[0].status == .applied && box.exists("in/a.txt alias") && box.exists("in/a.txt"))
    }

    @Test func externalToolsGetTheFileAsAnArgumentNeverThroughAShell() throws {
        let (box, runner, _) = try run([.showInFinder, .importToMusic, .importToTV, .notify(title: "T", body: "{fileName}")], files: ["in/zły; rm -rf ~ $(x).txt": "x"], on: "in/zły; rm -rf ~ $(x).txt")
        defer { box.cleanup() }
        let path = box.path("in/zły; rm -rf ~ $(x).txt")
        #expect(runner.calls[0].0 == "/usr/bin/open" && runner.calls[0].1 == ["-R", path])
        #expect(runner.calls[1].1.last == path && runner.calls[1].1.contains("--") && runner.calls[2].0 == "/usr/bin/osascript")
        #expect(runner.calls[3].1.suffix(2) == ["T", "zły; rm -rf ~ $(x).txt"])                 // token rozwinięty do nazwy, osobny argument
    }

    @Test func ignoreEndsTheChainAndPauseIsBounded() throws {
        #expect(SystemAction.pause(seconds: 0).problem != nil && SystemAction.pause(seconds: 31).problem != nil && SystemAction.pause(seconds: 3).problem == nil)
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history)
        let first = FileRule(name: "Ignoruj", actions: [.system(.ignore)], continueMatching: true)
        let second = FileRule(name: "Nie dojdzie", actions: [.trash])
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [first, second])
        var reserved = Set<String>()
        let result = processor.process(path: file, in: folder, dryRun: false, reserved: &reserved)
        #expect(result.matched.map(\.ruleName) == ["Ignoruj"] && box.exists("in/a.txt"))
    }

    @Test func problemsAndYAMLRoundTrip() throws {
        #expect(SystemAction.runAutomator(path: "relatywna/x.workflow").problem != nil && SystemAction.runAutomator(path: "~/x.workflow").problem == nil)
        #expect(SystemAction.notify(title: " ", body: "").problem != nil)
        let all: [SystemAction] = [.addComment("k"), .setExtensionHidden(false), .setLocked(true), .archive, .showInFinder, .makeAlias(destination: FilePattern("~/Aliasy")),
                                   .makeAlias(destination: nil), .importToMusic, .importToTV, .runAutomator(path: "~/a.workflow"), .pause(seconds: 4),
                                   .notify(title: "T", body: "B {name}"), .ignore]
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: all.map { .system($0) })])])
        #expect(try FileRuleFile.parse(yaml: FileRuleFile.encode(set)).folders[0].rules[0].actions == all.map { FileAction.system($0) })
    }
}

@Suite struct SyncUploadContentsAndUndoTests {
    @Test func uploadAddressesAreValidatedAndNeverCarryCredentials() {
        for good in ["https://s.example/a/", "sftp://host/dir", "ftps://h/x"] { #expect(SystemAction.uploadProblem(good) == nil, "\(good)") }
        for bad in ["http://x/", "ftp://h", "file:///etc", "https://user:pass@h/", "https://user@h/", "-o x https://h", "https:///a", "javascript:1", ""] {
            #expect(SystemAction.uploadProblem(bad) != nil, "\(bad)")
        }
    }

    @Test func syncAndUploadUseRsyncAndCurlWithoutAShellAndNeverDeleteInTheTarget() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a b.txt", "x")
        let history = try FileHistoryStore(path: ":memory:")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let runner = Recorder()
        let executor = FileActionExecutor(operations: ops, runner: runner, history: history)
        let rule = FileRule(name: "R", actions: [.system(.syncTo(destination: FilePattern(box.path("kopia")))), .system(.upload(url: "https://s.example/up"))])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        let outcomes = executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false)
        #expect(outcomes.allSatisfy { $0.status == .applied })
        #expect(runner.calls[0].0 == "/usr/bin/rsync" && runner.calls[0].1 == ["-a", "--update", file, box.path("kopia/a b.txt")] && !runner.calls[0].1.contains("--delete"))
        #expect(runner.calls[1].0 == "/usr/bin/curl" && runner.calls[1].1.suffix(4) == ["-T", file, "--", "https://s.example/up/"])
    }

    @Test func previewNeverRunsSyncOrUpload() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let runner = Recorder()
        let executor = FileActionExecutor(operations: ops, runner: runner, history: try FileHistoryStore(path: ":memory:"))
        let rule = FileRule(name: "R", actions: [.system(.upload(url: "https://s.example/up")), .system(.syncTo(destination: FilePattern(box.path("k"))))])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        _ = executor.execute(plan, rule: rule, folderID: UUID(), dryRun: true)
        #expect(runner.calls.isEmpty)
    }

    @Test func runRulesOnContentsProcessesTheChildrenOfAFolderAndStopsAtTheDepthLimit() throws {
        let box = try FSBox(); defer { box.cleanup() }
        try box.file("in/Folder/a.txt"); try box.file("in/Folder/sub/b.txt")
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history)
        let isDirectory = Condition(.kind, .conformsTo, .text("public.folder"))
        let dive = FileRule(name: "Zawartość", conditions: .leaf(isDirectory), actions: [.system(.runRulesOnContents)])
        let tag = FileRule(name: "Plik", conditions: .leaf(Condition(.fileExtension, .equals, .text("txt"))), actions: [.addTags(["t"])])
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [dive, tag])
        var reserved = Set<String>()
        let result = processor.process(path: box.path("in/Folder"), in: folder, dryRun: true, reserved: &reserved)
        let names = result.flattened.map { ($0.originalPath as NSString).lastPathComponent }
        #expect(Set(names) == ["Folder", "a.txt", "sub", "b.txt"], "\(names)")
        let report = FilePlanReport.rows(for: [result], in: folder)
        #expect(report.contains { $0.path.hasSuffix("b.txt") })
    }

    /// Folder przeniesiony tą samą regułą: zawartość jest przetwarzana w nowym miejscu, a podgląd pokazuje te same pliki co
    /// wykonanie (wcześniej wykonanie szukało zawartości pod starą ścieżką i nie robiło nic).
    @Test func contentsOfAMovedFolderAreProcessedWhereTheFolderEndedUp() throws {
        let box = try FSBox(); defer { box.cleanup() }
        try box.file("in/Folder/a.txt")
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: history)
        let isDirectory = Condition(.kind, .conformsTo, .text("public.folder"))
        let dive = FileRule(name: "Przenieś i przejrzyj", conditions: .leaf(isDirectory),
                            actions: [.move(destination: FilePattern(box.path("out")), conflict: .number), .system(.runRulesOnContents)])
        let tag = FileRule(name: "Plik", conditions: .leaf(Condition(.fileExtension, .equals, .text("txt"))), actions: [.addTags(["t"])])
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [dive, tag])
        var reserved = Set<String>()
        let preview = processor.process(path: box.path("in/Folder"), in: folder, dryRun: true, reserved: &reserved)
        var reservedRun = Set<String>()
        let run = processor.process(path: box.path("in/Folder"), in: folder, dryRun: false, reserved: &reservedRun)
        func names(_ r: RuleRunResult) -> [String] { r.flattened.map { ($0.originalPath as NSString).lastPathComponent }.sorted() }
        #expect(names(preview) == ["Folder", "a.txt"] && names(run) == names(preview), "\(names(run))")
        #expect(try SystemFileAttributes().read(path: box.path("out/Folder/a.txt")).tags == ["t"])
    }

    @Test func keepRelativePathRebuildsTheSubfolderStructureInTheTarget() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a/b/c.txt")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let rule = FileRule(name: "R", actions: [.copy(destination: FilePattern(box.path("out")), conflict: .number, options: PlacementOptions(keepRelativePath: true))])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved, watchedRoot: box.path("in"))
        #expect(plan[0].destination == box.path("out/a/b/c.txt"))
    }

    @Test func commentLockAndExtensionAreUndoneButUserChangesAreRespected() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        let history = try FileHistoryStore(path: ":memory:")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let executor = FileActionExecutor(operations: ops, runner: Recorder(), history: history)
        let rule = FileRule(name: "R", actions: [.system(.addComment("nowy")), .system(.setExtensionHidden(true))])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        let outcomes = executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false)
        #expect(outcomes.allSatisfy { $0.status == .applied })
        let coordinator = UndoCoordinator(operations: ops, history: history)
        let ids = try history.entries().compactMap(\.id)
        let results = ids.map { coordinator.undo(entryID: $0) }
        #expect(results.allSatisfy { $0.status == .undone }, "\(results.map { $0.message ?? "" })")
        #expect(try SystemFileAttributes().read(path: file).comment == nil || (try SystemFileAttributes().read(path: file).comment ?? "").isEmpty)
        // zmiana użytkownika po akcji blokuje cofnięcie komentarza
        let second = try FileActionExecutor(operations: ops, runner: Recorder(), history: history).execute(
            FilePlanner(exists: { ops.exists($0) }).plan(FileRule(name: "R2", actions: [.system(.addComment("a"))]), for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved),
            rule: FileRule(name: "R2", actions: [.system(.addComment("a"))]), folderID: UUID(), dryRun: false)
        try FileActionExecutor.writeComment("zmieniony ręcznie", at: file)
        let refused = coordinator.undo(entryID: try #require(try history.entries().first?.id))
        #expect(second[0].status == .applied && refused.status == .refused)
    }

    @Test func currentTimeSchedulesItsOwnNextTransition() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 8, minute: 15))!
        let evaluator = ConditionEvaluator(calendar: cal)
        let after = evaluator.nextTransition(of: .leaf(Condition(.currentTime, .isAfter, .number(9 * 60))), for: FileSnapshot(path: "/x"), context: EvaluationContext(now: now, calendar: cal))
        #expect(after == cal.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9, minute: 1)))
        let before = evaluator.nextTransition(of: .leaf(Condition(.currentTime, .isBefore, .number(9 * 60))), for: FileSnapshot(path: "/x"), context: EvaluationContext(now: now, calendar: cal))
        #expect(before == cal.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9, minute: 0)))
    }
}

private final class Recorder: FileProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(String, [String])] = []
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        lock.withLock { calls.append((executable, arguments)) }
        return FileProcessResult(status: 0, output: "", timedOut: false)
    }
}

@Suite struct OpenOptionsTests {
    @Test func openRoundTripsThroughYAMLAndOldFilesKeepComingToTheFront() throws {
        let actions: [FileAction] = [.open(.defaultApp), .open(.defaultApp, bringToFront: false), .open(.bundleIdentifier("com.apple.Preview"), bringToFront: false), .open(.bundleIdentifier("com.apple.Preview"))]
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: actions)])])
        #expect(try FileRuleFile.parse(yaml: FileRuleFile.encode(set)).folders[0].rules[0].actions == actions)
        let old = "version: 1\nfolders:\n  - id: 11111111-1111-1111-1111-111111111111\n    path: \"/tmp/x\"\n    rules:\n      - id: 22222222-2222-2222-2222-222222222222\n        name: \"R\"\n        actions: [{open: {app: \"com.apple.Preview\"}}, {open: default}]\n"
        #expect(try FileRuleFile.parse(yaml: old).folders[0].rules[0].actions == [.open(.bundleIdentifier("com.apple.Preview")), .open(.defaultApp)])
    }

    @Test func backgroundOpenPassesDashGBeforeTheApplicationAndThePath() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("in/a.txt")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let runner = Recorder()
        let executor = FileActionExecutor(operations: ops, runner: runner, history: try FileHistoryStore(path: ":memory:"))
        let rule = FileRule(name: "R", actions: [.open(.bundleIdentifier("com.apple.Preview"), bringToFront: false), .open(.defaultApp)])
        var reserved = Set<String>()
        let plan = FilePlanner(exists: { ops.exists($0) }).plan(rule, for: try SystemFileAttributes().read(path: file), now: Date(), reserved: &reserved)
        _ = executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false)
        #expect(runner.calls[0].1 == ["-g", "-b", "com.apple.Preview", file] && runner.calls[1].1 == [file])
    }
}
