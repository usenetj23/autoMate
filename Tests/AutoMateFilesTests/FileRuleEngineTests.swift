import Foundation
import Testing
import AutoMateCore
import AutoMateSources
@testable import AutoMateFiles

private final class FakeWatcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([FolderKeys.Change]) -> Void] = [:]
    private(set) var cancelled = 0
    private(set) var watchCalls = 0
    private var unavailable: Set<String> = []

    private struct Watch: FolderWatch {
        let onCancel: @Sendable () -> Void
        func cancel() { onCancel() }
    }

    func failWatching(_ path: String) { lock.withLock { _ = unavailable.insert(path) } }
    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        lock.withLock { watchCalls += 1 }
        if lock.withLock({ unavailable.contains(path) }) { throw SourceError.unavailable("folder nie istnieje") }
        lock.withLock { handlers[path] = onChanges }
        return Watch { [weak self] in self?.lock.withLock { self?.cancelled += 1; self?.handlers[path] = nil } }
    }
    func touch(_ folder: String, _ file: String) { lock.withLock { handlers[folder] }?([.init(path: file, kind: .added)]) }
    var watched: Set<String> { lock.withLock { Set(handlers.keys) } }
}

private final class Environment: TimeEnvironmentProviding, @unchecked Sendable {
    func start(onChange: @escaping @Sendable () -> Void) {}
    func stop() {}
}

private final class Wall: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date()
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [FileRuleEngineEvent] = []
    func add(_ item: FileRuleEngineEvent) { lock.withLock { items.append(item) } }
    var all: [FileRuleEngineEvent] { lock.withLock { items } }
}

private let folderID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let operations: FSBoxOperations
    let watcher = FakeWatcher()
    let wall = Wall()
    let results = Results()

    init() throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        operations = FSBoxOperations(trashFolder: box.path("kosz"))
    }

    var inFolder: String { box.path("in") }

    /// Pusty obserwowany folder: bez niego silnik słusznie zgłasza „folder nie istnieje”.
    func makeInFolder() throws { try FileManager.default.createDirectory(atPath: inFolder, withIntermediateDirectories: true) }

    func engine(_ folders: [WatchedFolder]) -> FileRuleEngine {
        let wall = self.wall, operations = self.operations, history = self.history, results = self.results
        let processor = FileRuleProcessor(operations: operations, history: history, now: { wall.date })
        return FileRuleEngine(
            folders: folders, processor: processor, operations: operations, history: history, watcher: watcher,
            environment: Environment(), now: { wall.date }, onResult: { results.add($0) })
    }

    func moveRule(to folder: String, matching text: String = "") -> FileRule {
        FileRule(
            name: "Przenieś", conditions: text.isEmpty ? .always : .leaf(Condition(.fileExtension, .equals, .text(text))),
            actions: [.move(destination: FilePattern(box.path(folder)), conflict: .number)])
    }

    func watched(_ rules: [FileRule], preview: Bool = false, depth: Int = 0, path: String? = nil, id: UUID = folderID) -> WatchedFolder {
        WatchedFolder(id: id, path: path ?? inFolder, recursionDepth: depth, previewOnly: preview, rules: rules)
    }

    /// Plik z datą modyfikacji sprzed doby: nie jest „świeży”, więc nie czeka na stabilizację.
    @discardableResult
    func oldFile(_ name: String, _ content: String = "treść") throws -> String {
        let path = try box.file(name, content)
        try FileManager.default.setAttributes([.modificationDate: wall.date.addingTimeInterval(-86_400)], ofItemAtPath: path)
        return path
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleEngineScanTests {
    @Test func startProcessesExistingStableFilesAndReportsThem() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt")
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        #expect(rig.box.exists("cel/a.txt") && !rig.box.exists("in/a.txt"))
        #expect(rig.results.all.count == 1 && rig.results.all[0].folderID == folderID && !rig.results.all[0].dryRun)
        #expect(engine.folderStatuses[folderID] == .watching)
        engine.stop()
    }

    @Test func aFileDatedInTheFutureIsRenamedOnce() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt", "x")
        try FileManager.default.setAttributes([.modificationDate: rig.wall.date.addingTimeInterval(86_400 * 30)], ofItemAtPath: path)
        let rename = FileRule(name: "Nazwa", conditions: .leaf(Condition(.fileExtension, .equals, .text("txt"))), actions: [.rename(pattern: FilePattern("p-{name}.{extension}"), conflict: .number)])
        let engine = rig.engine([rig.watched([rename])])
        engine.start(); engine.drain()
        engine.process(paths: try FileManager.default.contentsOfDirectory(atPath: rig.inFolder).map { rig.inFolder + "/" + $0 }, folderID: folderID, dryRun: false)
        for _ in 0..<4 {
            rig.wall.advance(600)
            for n in try FileManager.default.contentsOfDirectory(atPath: rig.inFolder) { rig.watcher.touch(rig.inFolder, rig.inFolder + "/" + n) }
            engine.drain(); engine.processDue(); engine.drain()
            engine.rescanAll(); engine.drain(); engine.processDue(); engine.drain()
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: rig.inFolder)
        #expect(names.count == 1 && names[0].components(separatedBy: "p-").count <= 2, "\(names)")
        engine.stop()
    }

    @Test func aTrashedFileLeavesNoMatchBehind() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/a.txt")
        let identity = try #require(rig.operations.identity(of: path))
        let rule = FileRule(name: "Kosz", conditions: .always, actions: [.trash])
        let engine = rig.engine([rig.watched([rule])])
        engine.start(); engine.drain()
        #expect(!rig.box.exists("in/a.txt"))
        let last = try rig.history.dateLastMatched(rule: rule.id, identity: identity)
        #expect(last == nil, "pamięć dopasowania po Koszu: \(String(describing: last))")
        engine.stop()
    }

    @Test func aFileRenamedByARuleStillGetsTheOtherRulesOfItsFolder() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt")
        let rename = FileRule(name: "Nazwa", conditions: .leaf(Condition(.name, .equals, .text("a"))), actions: [.rename(pattern: FilePattern("b.txt"), conflict: .number)])
        let tag = FileRule(name: "Tag", conditions: .leaf(Condition(.name, .equals, .text("b"))), actions: [.addTags(["gotowe"])])
        let engine = rig.engine([rig.watched([rename, tag])])
        engine.start(); engine.drain()
        rig.watcher.touch(rig.inFolder, rig.box.path("in/b.txt")); engine.drain()   // zdarzenie FSEvents o nowej nazwie
        #expect(rig.box.exists("in/b.txt"))
        #expect(rig.operations.tags(at: rig.box.path("in/b.txt")) == ["gotowe"])
        engine.stop()
    }

    @Test func systemJunkAndDownloadsInProgressAreNeverTouched() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/.DS_Store"); try rig.oldFile("in/film.mp4.crdownload"); try rig.oldFile("in/._a.txt")
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        #expect(!rig.box.exists("cel") && rig.results.all.isEmpty)
        engine.stop()
    }

    @Test func disabledFoldersAreNotWatchedOrScanned() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt")
        var folder = rig.watched([rig.moveRule(to: "cel")]); folder.enabled = false
        let engine = rig.engine([folder])
        engine.start(); engine.drain()
        #expect(rig.watcher.watched.isEmpty && rig.box.exists("in/a.txt"))
        #expect(engine.folderStatuses[folderID] == nil)
        engine.stop()
    }

    @Test func aFolderThatCannotBeWatchedIsAStatusNotAnErrorAndOthersKeepWorking() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt"); try rig.oldFile("drugi/b.txt")
        let other = UUID()
        rig.watcher.failWatching(rig.box.path("drugi"))
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")]), rig.watched([rig.moveRule(to: "cel2")], path: rig.box.path("drugi"), id: other)])
        engine.start(); engine.drain()
        #expect(engine.folderStatuses[other] == .unavailable("folder nie istnieje"))
        #expect(rig.box.exists("drugi/b.txt") && rig.box.exists("cel/a.txt"))
        engine.stop()
    }

    @Test func aMissingFolderIsUnavailableNotDeleted() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")], path: rig.box.path("nie-ma"))])
        engine.start(); engine.drain()
        if case .unavailable = engine.folderStatuses[folderID] {} else { Issue.record("oczekiwano statusu unavailable") }
        engine.stop()
    }

    @Test func subfoldersAreScannedOnlyWithinTheConfiguredDepth() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/sub/a.txt"); try rig.oldFile("in/sub/glebiej/b.txt")
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel", matching: "txt")], depth: 1)])
        engine.start(); engine.drain()
        #expect(rig.box.exists("cel/a.txt") && rig.box.exists("in/sub/glebiej/b.txt"))
        engine.stop()
    }

    @Test func runNowProcessesImmediatelyWithoutSettlingAndCanPreview() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.box.file("in/swiezy.txt")                              // świeży plik: obserwator by poczekał
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        let preview = engine.runNow(folderID: folderID, dryRun: true)
        #expect(preview.count == 1 && preview[0].matched.first?.outcomes.first?.status == .previewed && rig.box.exists("in/swiezy.txt"))
        let real = engine.runNow(folderID: folderID, dryRun: false)
        #expect(real.count == 1 && rig.box.exists("cel/swiezy.txt"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleEngineLiveTests {
    @Test func aFreshFileWaitsUntilItStopsChangingThenIsProcessed() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.makeInFolder()
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        let path = try rig.box.file("in/nowy.txt")
        rig.watcher.touch(rig.inFolder, path); engine.drain()
        #expect(rig.box.exists("in/nowy.txt"))                         // pierwsze spotkanie: czeka
        rig.wall.advance(0.5); engine.processDue(); engine.drain()
        #expect(rig.box.exists("in/nowy.txt"))                         // za wcześnie
        rig.wall.advance(1); engine.processDue(); engine.drain()
        #expect(rig.box.exists("cel/nowy.txt") && !rig.box.exists("in/nowy.txt"))
        engine.stop()
    }

    @Test func aFileThatKeepsChangingKeepsWaiting() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.makeInFolder()
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start()
        let path = try rig.box.file("in/rosnie.bin", "a")
        rig.watcher.touch(rig.inFolder, path); engine.drain()
        for step in 1...3 {
            rig.wall.advance(1.1)
            try Data(String(repeating: "b", count: step * 10).utf8).write(to: URL(fileURLWithPath: path))   // ktoś dopisuje
            engine.processDue(); engine.drain()
            #expect(rig.box.exists("in/rosnie.bin"), "krok \(step)")
        }
        rig.wall.advance(1.1); engine.processDue(); engine.drain()
        rig.wall.advance(1.1); engine.processDue(); engine.drain()
        #expect(rig.box.exists("cel/rosnie.bin"))
        engine.stop()
    }

    @Test func twoFoldersMovingAFileToEachOtherDoNotPingPongForever() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try FileManager.default.createDirectory(atPath: rig.box.path("cel"), withIntermediateDirectories: true)   // cel też jest obserwowany
        try rig.oldFile("in/a.txt")
        // „Z powrotem” oddaje plik do in (plik z innego folderu dostaje reguły tego folderu), ale reguła `in` już go znała: koniec
        let back = FileRule(name: "Z powrotem", conditions: .always, actions: [.move(destination: FilePattern(rig.box.path("in")), conflict: .number)])
        let target = rig.watched([back], path: rig.box.path("cel"), id: UUID())
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")]), target])
        engine.start(); engine.drain()
        for _ in 0..<3 {
            rig.watcher.touch(rig.box.path("cel"), rig.box.path("cel/a.txt")); engine.drain()
            rig.watcher.touch(rig.inFolder, rig.box.path("in/a.txt")); engine.drain()
            engine.rescanAll(); engine.drain()
        }
        let names = (try FileManager.default.contentsOfDirectory(atPath: rig.box.path("in"))) + (try FileManager.default.contentsOfDirectory(atPath: rig.box.path("cel")))
        #expect(names == ["a.txt"], "\(names)")                         // jeden plik, bez kopii „a 2.txt” i bez krążenia
        engine.stop()
    }

    @Test func stopCancelsWatchesAndLaterEventsDoNothing() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.makeInFolder()
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        #expect(rig.watcher.watched == [rig.inFolder])
        engine.stop()
        #expect(rig.watcher.cancelled == 1 && rig.watcher.watched.isEmpty)
        let path = try rig.oldFile("in/a.txt")
        rig.watcher.touch(rig.inFolder, path); engine.drain()
        #expect(rig.box.exists("in/a.txt"))
    }

    @Test func timeBasedRulesFireWhenTheirMomentArrivesWithoutPolling() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/stary.txt")
        let week = RelativeDuration(amount: 1, unit: .week)
        let rule = FileRule(
            name: "Stare", conditions: .leaf(Condition(.dateAdded, .inLast, .duration(week), negated: true)),
            actions: [.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)])
        let engine = rig.engine([rig.watched([rule])])
        engine.start(); engine.drain()
        #expect(rig.box.exists("in/stary.txt"))                          // świeży wpis „dodano”: jeszcze nie pasuje
        #expect(engine.nextWake != nil)                                  // ale silnik wie, kiedy to się zmieni
        rig.wall.advance(6 * 86_400); engine.processDue(); engine.drain()
        #expect(rig.box.exists("in/stary.txt"))
        rig.wall.advance(2 * 86_400); engine.processDue(); engine.drain()
        #expect(rig.box.exists("archiwum/stary.txt"))
        #expect(engine.nextWake == nil)
        engine.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleEnginePreviewTests {
    @Test func previewOnlyFoldersLogButChangeNothingAndDoNotRepeat() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt")
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")], preview: true)])
        engine.start(); engine.drain()
        #expect(rig.box.exists("in/a.txt") && !rig.box.exists("cel"))
        #expect(rig.results.all.count == 1 && rig.results.all[0].dryRun)
        let logged = try rig.history.count()
        engine.rescanAll(); engine.drain()                               // nic się nie zmieniło: bez nowych wpisów
        #expect(try rig.history.count() == logged && rig.results.all.count == 1)
        try Data("zmiana".utf8).write(to: URL(fileURLWithPath: rig.box.path("in/a.txt")))
        try FileManager.default.setAttributes([.modificationDate: rig.wall.date.addingTimeInterval(-86_400)], ofItemAtPath: rig.box.path("in/a.txt"))
        engine.rescanAll(); engine.drain()                               // plik się zmienił: nowy podgląd
        #expect(rig.results.all.count == 2)
        engine.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleEngineVolumeTests {
    @Test func aFolderOnAnUnmountedVolumeNamesTheMissingDisk() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")], path: "/Volumes/__autoMateNieMaTegoDysku__/in")])
        engine.start(); engine.drain()
        #expect(engine.folderStatuses[folderID] == .unavailable("dysk niezamontowany: __autoMateNieMaTegoDysku__"))
        engine.stop()
    }

    @Test func retryStartsWatchingOnceTheFolderAppearsAndScansIt() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let later = rig.box.path("pozniej")
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")], path: later)])
        engine.start(); engine.drain()
        engine.retryUnavailable(); engine.drain()                                  // wciąż nie ma: bez zmian i bez awarii
        #expect(engine.folderStatuses[folderID] == .unavailable("folder nie istnieje"))
        try FileManager.default.createDirectory(atPath: later, withIntermediateDirectories: true)
        try rig.oldFile("pozniej/a.txt")
        engine.retryUnavailable(); engine.drain()
        #expect(engine.folderStatuses[folderID] == .watching)
        #expect(rig.box.exists("cel/a.txt") && !rig.box.exists("pozniej/a.txt"))
        #expect(rig.watcher.watched == [later])
        engine.stop()
    }

    @Test func retryNeverRewatchesHealthyFolders() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.makeInFolder()
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        let calls = rig.watcher.watchCalls
        engine.retryUnavailable(); engine.retryUnavailable(); engine.drain()
        #expect(rig.watcher.watchCalls == calls && rig.watcher.watched == [rig.inFolder])
        engine.stop()
    }

    @Test func retryBeforeStartOrAfterStopDoesNothing() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.makeInFolder()
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.retryUnavailable(); engine.drain()
        #expect(rig.watcher.watchCalls == 0)
        engine.start(); engine.drain(); engine.stop()
        let calls = rig.watcher.watchCalls
        engine.retryUnavailable(); engine.drain()
        #expect(rig.watcher.watchCalls == calls)
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleEngineAccessTests {
    @Test func aFolderWeAreNotAllowedToReadIsReportedWithTheFullDiskAccessHintAndIsNotScanned() throws {
        let rig = try Rig(); defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.inFolder)
            rig.box.cleanup()
        }
        try rig.oldFile("in/a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: rig.inFolder)     // jak folder chroniony przez TCC
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        guard case .unavailable(let reason)? = engine.folderStatuses[folderID] else { Issue.record("oczekiwano statusu unavailable"); return }
        #expect(reason.contains("brak dostępu") && reason.contains("Pełny dostęp do dysku"))
        #expect(rig.watcher.watched.isEmpty)
        engine.stop()
    }

    @Test func accessGrantedLaterIsPickedUpByRetry() throws {
        let rig = try Rig(); defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.inFolder)
            rig.box.cleanup()
        }
        try rig.oldFile("in/a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: rig.inFolder)
        let engine = rig.engine([rig.watched([rig.moveRule(to: "cel")])])
        engine.start(); engine.drain()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.inFolder)
        engine.retryUnavailable(); engine.drain()
        #expect(engine.folderStatuses[folderID] == .watching && rig.box.exists("cel/a.txt"))
        engine.stop()
    }
}
