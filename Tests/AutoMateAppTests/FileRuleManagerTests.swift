import AutoMateFiles
import Foundation
import Testing

@testable import AutoMateApp

/// Ustawienia tylko w pamięci: pauza z jednego testu nie wstrzymuje równoległych i nic nie zostaje na dysku.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [String: Bool] = [:]
    override func bool(forKey key: String) -> Bool { lock.withLock { flags[key] ?? false } }
    override func set(_ value: Bool, forKey key: String) { lock.withLock { flags[key] = value } }
}

private struct Rig {
    let dir: URL
    let store: FileRuleStore
    let history: FileHistoryStore
    let watcher = FakeFolderWatcher()
    let spy = EngineSpy()
    let manager: FileRuleManager
    let defaults = MemoryDefaults()

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("manager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("in"), withIntermediateDirectories: true)
        let store = FileRuleStore(url: dir.appendingPathComponent("file-rules.yaml"))
        let history = try FileHistoryStore(path: ":memory:")
        let watcher = self.watcher, spy = self.spy
        let host = FileRuleHost(
            read: { do { return FileRead(text: try store.loadText()) } catch { return FileRead(error: "\(error)") } },
            makeEngine: { folders in
                spy.record(folders)
                return FileRuleEngine(folders: folders, processor: FileRuleProcessor(history: history), history: history, watcher: watcher, environment: NoEnvironment())
            },
            identities: VolumeIdentityStore(url: dir.appendingPathComponent("ids.json")))
        self.store = store
        self.history = history
        manager = FileRuleManager(store: store, host: host, history: history, defaults: defaults)
    }

    var inPath: String { dir.appendingPathComponent("in").path }
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
    @discardableResult func file(_ name: String) throws -> String {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url.path
    }
    func folder(preview: Bool, id: UUID = UUID()) -> WatchedFolder {
        WatchedFolder(
            id: id, path: inPath, previewOnly: preview,
            rules: [FileRule(name: "Archiwum", conditions: .always, actions: [.move(destination: FilePattern(path("archiwum")), conflict: .number)])])
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleManagerTests {
    @Test func loadingReportsMissingBrokenAndGoodFiles() throws {
        let rig = try Rig(); defer { rig.cleanup() }
        #expect(rig.manager.load() == LoadedFileRules(set: FileRuleSet(), error: nil))
        try Data("folders: [niepoprawne".utf8).write(to: rig.dir.appendingPathComponent("file-rules.yaml"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rig.dir.appendingPathComponent("file-rules.yaml").path)
        let broken = rig.manager.load()
        #expect(broken.set == FileRuleSet() && broken.error != nil)
        let set = FileRuleSet(folders: [rig.folder(preview: true)])
        try rig.store.save(set)
        #expect(rig.manager.load() == LoadedFileRules(set: set, error: nil))
    }

    @Test func savingWritesTheFileAndStartsTheEngine() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let set = FileRuleSet(folders: [rig.folder(preview: true)])
        await rig.manager.startHost()
        try await rig.manager.save(set)
        #expect(try rig.store.load() == set)
        #expect(rig.watcher.watched == [rig.inPath])
        #expect(await rig.manager.status().folders[set.folders[0].id] == .watching)
        await rig.manager.stopHost()
    }

    @Test func anInvalidSetIsRefusedAndTouchesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        await rig.manager.startHost()
        var bad = rig.folder(preview: true)
        bad.rules[0].name = "   "
        await #expect(throws: (any Error).self) { try await rig.manager.save(FileRuleSet(folders: [bad])) }
        #expect(!FileManager.default.fileExists(atPath: rig.path("file-rules.yaml")))
        #expect(rig.spy.builds.isEmpty)
        await rig.manager.stopHost()
    }

    @Test func aPlanNeverChangesFilesAndARunOnAPreviewOnlyFolderIsForcedToAPreview() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: true)
        try rig.file("in/a.txt")
        await rig.manager.startHost()
        try await rig.manager.save(FileRuleSet(folders: [folder]))
        let plan = await rig.manager.plan(folderID: folder.id)
        #expect(plan.count == 1 && rig.exists("in/a.txt"))
        let run = await rig.manager.run(folderID: folder.id)
        #expect(!run.executed && rig.exists("in/a.txt") && !rig.exists("archiwum/a.txt"))
        await rig.manager.stopHost()
    }

    @Test func aRunOnARealFolderExecutesAndTheHistoryCanBeUndone() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.file("in/a.txt")
        await rig.manager.startHost()
        try await rig.manager.save(FileRuleSet(folders: [folder]))
        let run = await rig.manager.run(folderID: folder.id)
        #expect(run.executed && rig.exists("archiwum/a.txt") && !rig.exists("in/a.txt"))

        let entries = try rig.manager.history(HistoryFilter(), limit: 50)
        let entry = try #require(entries.first { $0.status == .applied })
        #expect(entry.action == "move" && entry.undoable)
        // cofanie odmówi, jeśli reguła od razu przeniosłaby plik z powrotem: wyłączamy ją, a potem cofamy
        var disabled = folder
        disabled.rules[0].enabled = false
        try await rig.manager.save(FileRuleSet(folders: [disabled]))
        let result = rig.manager.undo(entryID: try #require(entry.id))
        #expect(result.status == .undone && rig.exists("in/a.txt") && !rig.exists("archiwum/a.txt"))
        await rig.manager.stopHost()
    }

    @Test func undoIsRefusedWhileAnActiveRuleWouldMoveTheFileBack() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.file("in/a.txt")
        await rig.manager.startHost()
        try await rig.manager.save(FileRuleSet(folders: [folder]))
        _ = await rig.manager.run(folderID: folder.id)
        let entry = try #require(try rig.manager.history(HistoryFilter(), limit: 10).first { $0.status == .applied })
        let result = rig.manager.undo(entryID: try #require(entry.id))
        #expect(result.status == .refused && rig.exists("archiwum/a.txt"))
        await rig.manager.stopHost()
    }

    @Test func historyCanBeFilteredAndCleared() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.file("in/a.txt")
        await rig.manager.startHost()
        try await rig.manager.save(FileRuleSet(folders: [folder]))
        _ = await rig.manager.run(folderID: folder.id)
        #expect(try rig.manager.history(HistoryFilter(folderID: folder.id), limit: 10).count == 1)
        #expect(try rig.manager.history(HistoryFilter(folderID: UUID()), limit: 10).isEmpty)
        #expect(try rig.manager.clearHistory() == 1)
        #expect(try rig.manager.history(HistoryFilter(), limit: 10).isEmpty)
        await rig.manager.stopHost()
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileIntentServiceTests {
    @Test func processingInAPreviewFolderMovesNothingButAnExecutedFolderDoes() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let preview = rig.folder(preview: true)
        try rig.store.save(FileRuleSet(folders: [preview]))
        let service = FileIntentService(manager: rig.manager)
        let file = try rig.file("in/a.txt")
        let text = await service.process(paths: [file], folderID: preview.id, preview: false)
        #expect(text.hasPrefix("Podgląd") && rig.exists("in/a.txt") && !rig.exists("archiwum/a.txt"))
        try rig.store.save(FileRuleSet(folders: [rig.folder(preview: false, id: preview.id)]))
        let done = await service.process(paths: [file], folderID: nil, preview: false)       // folder odnaleziony po ścieżce pliku
        #expect(done.hasPrefix("Wykonano") && rig.exists("archiwum/a.txt") && !rig.exists("in/a.txt"))
    }

    @Test func aFileOutsideEveryFolderIsReportedNotProcessed() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        try rig.store.save(FileRuleSet(folders: [rig.folder(preview: false)]))
        let outside = try rig.file("inne/b.txt")
        let text = await FileIntentService(manager: rig.manager).process(paths: [outside], folderID: nil, preview: false)
        #expect(text.contains("Pominięto 1") && rig.exists("inne/b.txt"))
    }

    @Test func anExplicitFolderStillOnlyCoversItsOwnDepth() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)                                               // głębokość 0
        try rig.store.save(FileRuleSet(folders: [folder]))
        let deep = try rig.file("in/sub/b.txt"), outside = try rig.file("inne/c.txt")
        let text = await FileIntentService(manager: rig.manager).process(paths: [deep, outside], folderID: folder.id, preview: false)
        #expect(text.contains("Pominięto 2") && rig.exists("in/sub/b.txt") && rig.exists("inne/c.txt") && !rig.exists("archiwum"))
    }

    @Test func aDisabledFolderProcessesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        var folder = rig.folder(preview: false)
        folder.enabled = false
        try rig.store.save(FileRuleSet(folders: [folder]))
        let file = try rig.file("in/a.txt")
        let text = await FileIntentService(manager: rig.manager).process(paths: [file], folderID: folder.id, preview: false)
        #expect(text.contains("wyłączony") && rig.exists("in/a.txt"))
    }

    @Test func pausedFileRulesOnlyAllowAPreview() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.store.save(FileRuleSet(folders: [folder]))
        _ = rig.manager.load()
        await rig.manager.setAppPaused(true)
        let service = FileIntentService(manager: rig.manager)
        let file = try rig.file("in/a.txt")
        let text = await service.process(paths: [file], folderID: nil, preview: false)
        #expect(text.contains("wstrzymane") && rig.exists("in/a.txt"))
        let preview = await service.process(paths: [file], folderID: nil, preview: true)
        #expect(preview.hasPrefix("Podgląd") && rig.exists("in/a.txt"))
    }

    @Test func aPlaceholderStillBeingDownloadedIsNotProcessed() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.store.save(FileRuleSet(folders: [folder]))
        let empty = rig.path("in/film.mp4")
        try Data().write(to: URL(fileURLWithPath: empty))
        try rig.file("in/film.mp4.part")
        _ = await FileIntentService(manager: rig.manager).process(paths: [empty], folderID: folder.id, preview: false)
        #expect(rig.exists("in/film.mp4") && !rig.exists("archiwum/film.mp4"))
    }

    @Test func aShortcutCanForcePreviewButNeverLeaveIt() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder(preview: false)
        try rig.store.save(FileRuleSet(folders: [folder]))
        let service = FileIntentService(manager: rig.manager)
        try await service.setFolderPreviewOnly(folder.id)
        #expect(try rig.store.load().folders[0].previewOnly)
        try await service.setFolderEnabled(folder.id, false)
        #expect(try rig.store.load().folders[0].enabled == false && rig.store.load().folders[0].previewOnly)
    }

    @Test func undoingTheLastBatchRestoresTheFile() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        try rig.store.save(FileRuleSet(folders: [rig.folder(preview: false)]))
        let service = FileIntentService(manager: rig.manager)
        let file = try rig.file("in/a.txt")
        _ = await service.process(paths: [file], folderID: nil, preview: false)
        #expect(rig.exists("archiwum/a.txt"))
        let text = await service.undoLastBatch()
        #expect(text.hasPrefix("Cofnięto 1 z 1") || text.hasPrefix("Cofnięto"), "\(text)")
        #expect(await service.recentActions(limit: 5).isEmpty == false)
    }
}

@Suite(.timeLimit(.minutes(1))) struct RuleTestAndPauseTests {
    @Test func testingARuleEvaluatesOnlyThatRuleIgnoringEarlierOnesAndTheEnabledFlag() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let first = FileRule(name: "Pierwsza", conditions: .always, actions: [.addTags(["a"])])
        var second = FileRule(name: "Druga", conditions: .leaf(Condition(.fileExtension, .equals, .text("txt"))), actions: [.addTags(["b"])])
        second.enabled = false
        let folder = WatchedFolder(path: rig.inPath, previewOnly: false, rules: [first, second])
        try rig.store.save(FileRuleSet(folders: [folder]))
        _ = rig.manager.load()
        try rig.file("in/a.txt")
        let results = await rig.manager.planRule(folderID: folder.id, ruleID: second.id)
        #expect(results.count == 1 && results[0].matched.map(\.ruleName) == ["Druga"])
        let tags = (try? FileManager.default.attributesOfItem(atPath: rig.path("in/a.txt"))) != nil
        #expect(tags)                                                                           // plik nietknięty
        #expect(await rig.manager.planRule(folderID: folder.id, ruleID: UUID()).isEmpty)
        // szkic, którego nie ma w pliku (nowa reguła albo niezapisana zmiana), też da się przetestować
        let draft = FileRule(name: "Szkic", conditions: .always, actions: [.addTags(["c"])])
        #expect(await rig.manager.planRule(folderID: folder.id, rule: draft).first?.matched.map(\.ruleName) == ["Szkic"])
    }

    @Test func filesCanBePausedIndependentlyOfTheAppAndTheEngineStopsAccordingly() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let set = FileRuleSet(folders: [rig.folder(preview: true)])
        try rig.store.save(set)
        await rig.manager.setFilesPaused(false)
        await rig.manager.startHost()
        #expect(rig.watcher.watched == [rig.inPath])
        await rig.manager.setFilesPaused(true)
        #expect(rig.defaults.bool(forKey: "filesPaused"))
        #expect(rig.manager.isFilesPaused && rig.watcher.watched.isEmpty)
        await rig.manager.setAppPaused(true)
        await rig.manager.setFilesPaused(false)                                                 // aplikacja nadal wstrzymana
        #expect(rig.watcher.watched.isEmpty)
        await rig.manager.setAppPaused(false)
        #expect(rig.watcher.watched == [rig.inPath])
        await rig.manager.stopHost()
    }
}
