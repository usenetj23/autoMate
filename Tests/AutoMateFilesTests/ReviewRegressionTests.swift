import AutoMateCore
import Foundation
import Testing
import AutoMateSources
@testable import AutoMateFiles

private final class Watcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([FolderKeys.Change]) -> Void] = [:]
    private struct Watch: FolderWatch { let onCancel: @Sendable () -> Void; func cancel() { onCancel() } }
    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        lock.withLock { handlers[path] = onChanges }
        return Watch { [weak self] in self?.lock.withLock { self?.handlers[path] = nil } }
    }
    func touch(_ folder: String, _ file: String) { lock.withLock { handlers[folder] }?([.init(path: file, kind: .modified)]) }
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
private final class CountingRunner: FileProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls = 0
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        lock.withLock { calls += 1 }
        return FileProcessResult(status: 0, output: "", timedOut: false)
    }
}

/// Skrót/skrypt, który zmienia plik w miejscu, a jego praca trwa (zegar idzie naprzód).
private final class InPlaceRunner: FileProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls = 0
    let wall: Wall
    var target = ""
    var atomic = false
    init(wall: Wall) { self.wall = wall }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        lock.withLock { calls += 1 }
        wall.advance(2)
        try? Data("przetworzone".utf8).write(to: URL(fileURLWithPath: target), options: atomic ? .atomic : [])
        try? FileManager.default.setAttributes([.modificationDate: wall.date], ofItemAtPath: target)
        return FileProcessResult(status: 0, output: "", timedOut: false)
    }
}

private let folderID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let operations: FSBoxOperations
    let watcher = Watcher()
    let wall = Wall()
    let runner = CountingRunner()

    init() throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        operations = FSBoxOperations(trashFolder: box.path("kosz"))
    }

    var inPath: String { box.path("in") }

    func engine(_ folders: [WatchedFolder]) -> FileRuleEngine {
        let wall = self.wall, operations = self.operations, history = self.history, runner = self.runner
        let executor = FileActionExecutor(operations: operations, runner: runner, history: history, now: { wall.date })
        let processor = FileRuleProcessor(operations: operations, executor: executor, history: history, now: { wall.date })
        return FileRuleEngine(folders: folders, processor: processor, operations: operations, history: history, watcher: watcher, environment: Environment(), now: { wall.date })
    }

    func folder(_ rules: [FileRule], depth: Int = 0, path: String? = nil, id: UUID = folderID) -> WatchedFolder {
        WatchedFolder(id: id, path: path ?? inPath, recursionDepth: depth, previewOnly: false, rules: rules)
    }

    @discardableResult
    func oldFile(_ name: String, _ content: String = "treść") throws -> String {
        let path = try box.file(name, content)
        try FileManager.default.setAttributes([.modificationDate: wall.date.addingTimeInterval(-86_400)], ofItemAtPath: path)
        return path
    }
}

@Suite(.timeLimit(.minutes(1))) struct ReviewRegressionTests {
    // H1: akcja, która zostawia plik na miejscu, nie powtarza się przy każdym skanie
    @Test func aCopyIsMadeOnceNotOnEveryScanOrRestart() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.pdf")
        let copy = FileRule(name: "Kopia", conditions: .always, actions: [.copy(destination: FilePattern(rig.box.path("backup")), conflict: .number)])
        let engine = rig.engine([rig.folder([copy])])
        engine.start(); engine.drain()
        engine.rescanAll(); engine.drain()                                      // wybudzenie, zapis reguł, podłączenie dysku…
        engine.stop()
        let second = rig.engine([rig.folder([copy])])                           // restart programu
        second.start(); second.drain(); second.rescanAll(); second.drain(); second.stop()
        #expect(rig.box.exists("backup/a.pdf") && !rig.box.exists("backup/a 2.pdf") && !rig.box.exists("backup/a 3.pdf"))
    }

    @Test func aScriptAndAShortcutRunOncePerFileUntilItChanges() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/a.txt")
        let rule = FileRule(name: "Skrypt", conditions: .always, actions: [.runShortcut(name: "X")])
        let engine = rig.engine([rig.folder([rule])])
        engine.start(); engine.drain()
        engine.rescanAll(); engine.drain(); engine.rescanAll(); engine.drain()
        #expect(rig.runner.calls == 1)
        // plik zmieniony po dopasowaniu: reguła ma prawo zadziałać znowu
        try Data("nowa treść".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: rig.wall.date.addingTimeInterval(3_600)], ofItemAtPath: path)
        rig.wall.advance(7_200)
        engine.rescanAll(); engine.drain()
        #expect(rig.runner.calls == 2)
        engine.stop()
    }

    // Pętla: akcja zmieniająca plik w miejscu (skrypt, Skrót) nie może uruchamiać reguły w kółko.
    @Test(arguments: [false, true])
    func anActionThatChangesTheFileInPlaceDoesNotRunAgainOnItsOwnResult(atomic: Bool) throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/a.heic")
        let runner = InPlaceRunner(wall: rig.wall); runner.target = path; runner.atomic = atomic   // atomowo = nowy i-węzeł
        let wall = rig.wall, operations = rig.operations, history = rig.history
        let executor = FileActionExecutor(operations: operations, runner: runner, history: history, now: { wall.date })
        let processor = FileRuleProcessor(operations: operations, executor: executor, history: history, now: { wall.date })
        let rule = FileRule(name: "Konwersja", conditions: .always, actions: [.runShortcut(name: "Convert")])
        let engine = FileRuleEngine(folders: [rig.folder([rule])], processor: processor, operations: operations, history: history,
                                    watcher: rig.watcher, environment: Environment(), now: { wall.date })
        engine.start(); engine.drain()
        rig.wall.advance(30)
        engine.rescanAll(); engine.drain(); engine.rescanAll(); engine.drain()
        #expect(runner.calls == 1)
        engine.stop()
    }

    @Test func anExplicitRunNowStillForcesTheRuleAgain() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.txt")
        let rule = FileRule(name: "Skrypt", conditions: .always, actions: [.runShortcut(name: "X")])
        let engine = rig.engine([rig.folder([rule])])
        engine.start(); engine.drain()
        #expect(rig.runner.calls == 1)
        _ = engine.runNow(folderID: folderID, dryRun: false)                    // użytkownik prosi wprost
        #expect(rig.runner.calls == 2)
        engine.stop()
    }

    // H2: reguła zmieniająca nazwę nie zapętla się dla pliku, który silnik już znał
    @Test func aRenameRuleDoesNotKeepPrefixingTheNameOfAKnownFile() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/a.txt")
        let rename = FileRule(name: "Prefiks", conditions: .always, actions: [.rename(pattern: FilePattern("OLD {name}.{extension}"), conflict: .number)])
        let engine = rig.engine([rig.folder([rename])])
        // plik jest już znany silnikowi (przeszedł wcześniej przez reguły bez zmiany ścieżki)
        try rig.history.remember(PathRecord(path: path, folderID: folderID, identity: FileIdentity.of(path: path), isOutput: false, lastSeen: rig.wall.date))
        engine.start(); engine.drain()
        let renamed = rig.box.path("in/OLD a.txt")
        for _ in 0..<3 { rig.watcher.touch(rig.inPath, renamed); engine.drain(); engine.rescanAll(); engine.drain() }
        let names = try FileManager.default.contentsOfDirectory(atPath: rig.inPath)
        #expect(names == ["OLD a.txt"], "\(names)")
        engine.stop()
    }

    // Plik przeniesiony akcją do INNEGO obserwowanego folderu dostaje reguły tamtego folderu (Downloads → DMGs → „Otwórz”)
    @Test func aFileMovedIntoAnotherWatchedFolderGetsThatFoldersRules() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.box.file("out/.keep", "")
        try rig.oldFile("in/a.dmg")
        let otherID = UUID()
        let move = FileRule(name: "Przenieś", conditions: .always, actions: [.move(destination: FilePattern(rig.box.path("out")), conflict: .number)])
        let open = FileRule(name: "Skrót", conditions: .always, actions: [.runShortcut(name: "X")])
        let engine = rig.engine([rig.folder([move]), rig.folder([open], path: rig.box.path("out"), id: otherID)])
        engine.start(); engine.drain()
        rig.watcher.touch(rig.box.path("out"), rig.box.path("out/a.dmg")); engine.drain()
        #expect(rig.box.exists("out/a.dmg") && rig.runner.calls == 1, "wywołania: \(rig.runner.calls)")
        engine.stop()
    }

    // H3: timer wiekowy nie dotyka pliku, który opuścił folder
    @Test func theAgeTimerDoesNotApplyAFoldersRulesToAFileThatLeftIt() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let week = RelativeDuration(amount: 3, unit: .day)
        let old = FileRule(name: "Stare do Kosza", conditions: .leaf(Condition(.dateAdded, .inLast, .duration(week), negated: true)), actions: [.trash])
        let keep = FileRule(name: "Zachowaj", conditions: .leaf(Condition(.name, .contains, .text("keep"))), actions: [.move(destination: FilePattern(rig.box.path("Keep")), conflict: .number)])
        try rig.oldFile("in/keep.txt")
        let engine = rig.engine([rig.folder([keep, old])])
        engine.start(); engine.drain()
        #expect(rig.box.exists("Keep/keep.txt"))                                // przeniesiony do folderu nieobserwowanego
        rig.wall.advance(5 * 86_400)
        engine.processDue(); engine.drain()
        #expect(rig.box.exists("Keep/keep.txt") && !rig.box.exists("kosz/keep.txt"))
        #expect(engine.nextWake == nil)                                         // i nie czeka na niego żaden termin
        engine.stop()
    }

    // M1: gotowość jest sprawdzana także dla starych plików i przy „Uruchom teraz”
    @Test func anEmptyFileWithAPartialSiblingIsNeverProcessed() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/x.pdf", "")                                         // pusty plik zastępczy Firefoksa
        try rig.oldFile("in/x.pdf.part", "trwa")
        let move = FileRule(name: "Przenieś", conditions: .leaf(Condition(.fileExtension, .equals, .text("pdf"))), actions: [.move(destination: FilePattern(rig.box.path("Docs")), conflict: .number)])
        let engine = rig.engine([rig.folder([move])])
        engine.start(); engine.drain()
        _ = engine.runNow(folderID: folderID, dryRun: false)
        #expect(rig.box.exists("in/x.pdf") && !rig.box.exists("Docs/x.pdf"))
        engine.stop()
    }

    // M5: sortowanie do podfolderu jest śledzone i cofalne
    @Test func sortingIntoASubfolderContinuesTheChainAndCanBeUndone() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.oldFile("in/a.pdf")
        let sort = FileRule(name: "Sortuj", conditions: .always, actions: [.sortIntoSubfolder(FilePattern("{extension}"))], continueMatching: true)
        let tag = FileRule(name: "Tag", conditions: .always, actions: [.addTags(["posortowane"])])
        let engine = rig.engine([rig.folder([sort, tag])])
        engine.start(); engine.drain()
        #expect(rig.box.exists("in/pdf/a.pdf"))
        #expect(rig.operations.tags(at: rig.box.path("in/pdf/a.pdf")) == ["posortowane"])      // kolejna reguła zobaczyła nową ścieżkę
        engine.stop()
        let entry = try #require(try rig.history.entries().first { $0.action == "sortIntoSubfolder" })
        let coordinator = UndoCoordinator(operations: rig.operations, history: rig.history, folders: { [] })
        let tagEntry = try #require(try rig.history.entries().first { $0.action == "addTags" })
        _ = coordinator.undo(entryID: try #require(tagEntry.id))
        #expect(coordinator.undo(entryID: try #require(entry.id)).status == .undone)
        #expect(rig.box.exists("in/a.pdf") && !rig.box.exists("in/pdf/a.pdf"))
    }

    // M4: zmiana samej wielkości liter
    @Test func renamingOnlyTheCaseOfAFileWorks() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/IMG.JPG")
        let rule = FileRule(name: "Małe", conditions: .always, actions: [.rename(pattern: FilePattern("IMG.jpg"), conflict: .number)])
        let engine = rig.engine([rig.folder([rule])])
        engine.start(); engine.drain()
        let names = try FileManager.default.contentsOfDirectory(atPath: rig.inPath)
        #expect(names == ["IMG.jpg"], "\(names) \(path)")
        engine.stop()
    }

    // niski priorytet: ta sama ścieżka nie jest oceniana dwa razy w jednym przebiegu timera
    @Test func aPathWaitingForBothSettlingAndAgingIsEvaluatedOnce() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.oldFile("in/a.txt")
        let rule = FileRule(name: "Skrypt", conditions: .always, actions: [.runShortcut(name: "X")])
        let engine = rig.engine([rig.folder([rule])])
        engine.start(); engine.drain()
        engine.processDue(); engine.drain()
        #expect(rig.runner.calls == 1 && FileManager.default.fileExists(atPath: path))
        engine.stop()
    }
}
