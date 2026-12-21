import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakeHotkeyProvider: HotkeyProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var press: (@Sendable (String) -> Void)?
    private(set) var registered: [String: HotKey] = [:]
    private(set) var unregisterCount = 0
    var failure: HotkeyError?

    func register(_ hotkeys: [String: HotKey], onPress: @escaping @Sendable (String) -> Void) throws {
        if let failure { throw failure }
        lock.withLock {
            registered = hotkeys
            press = onPress
        }
    }

    func unregister() {
        lock.withLock {
            unregisterCount += 1
            registered = [:]
            press = nil
        }
    }

    func fire(_ name: String) { lock.withLock { press }?(name) }
}

private let command = HotKey(keyCode: 40, modifiers: HotKey.command, label: "⌘K")

@Suite struct HotkeySourceTests {
    @Test func providesItsOwnPrefixAndStartsAtZero() async {
        let source = HotkeySource(hotkeys: ["t-a": command], provider: FakeHotkeyProvider())
        #expect(source.provides == ["hotkey.*"])
        #expect(await source.snapshot() == ["hotkey.t-a.count": .int(0)])
    }

    @Test func pressIncrementsAndEmitsTheCounter() async throws {
        let provider = FakeHotkeyProvider()
        let source = HotkeySource(hotkeys: ["t-a": command, "t-b": command], provider: provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()

        provider.fire("t-a")
        #expect(await iterator.next()?.values["hotkey.t-a.count"] == .int(1))
        provider.fire("t-a")
        #expect(await iterator.next()?.values["hotkey.t-a.count"] == .int(2))
        provider.fire("t-b")
        #expect(await iterator.next()?.values["hotkey.t-b.count"] == .int(1))
        #expect(await source.snapshot()["hotkey.t-a.count"] == .int(2))
        #expect(provider.registered.count == 2)
    }

    @Test func takenKeyBecomesUnavailableWithItsLabel() async {
        let provider = FakeHotkeyProvider()
        provider.failure = .taken("⌘K")
        let source = HotkeySource(hotkeys: ["t-a": command], provider: provider)
        await #expect(throws: SourceError.unavailable("skrót ⌘K jest już zajęty przez inną aplikację")) {
            try await source.start { _ in }
        }
    }

    @Test func genericFailureBecomesUnavailable() async {
        let provider = FakeHotkeyProvider()
        provider.failure = .failed("nie można zarejestrować skrótu ⌘K")
        let source = HotkeySource(hotkeys: ["t-a": command], provider: provider)
        await #expect(throws: SourceError.unavailable("nie można zarejestrować skrótu ⌘K")) {
            try await source.start { _ in }
        }
    }

    @Test func stopUnregistersAndPressesAfterwardsAreIgnored() async throws {
        let provider = FakeHotkeyProvider()
        let source = HotkeySource(hotkeys: ["t-a": command], provider: provider)
        let log = LockedUpdates()
        try await source.start { log.add($0) }
        await source.stop()
        provider.fire("t-a")
        #expect(provider.unregisterCount == 1)
        #expect(provider.registered.isEmpty)
        #expect(log.count == 0)
    }

    @Test func emptyListStartsWithoutRegistering() async throws {
        let provider = FakeHotkeyProvider()
        let source = HotkeySource(hotkeys: [:], provider: provider)
        try await source.start { _ in }
        #expect(provider.registered.isEmpty)
        #expect(await source.snapshot().isEmpty)
    }

    @Test func carbonModifierMapping() {
        #expect(SystemHotkeyProvider.carbonModifiers(HotKey.command) == 256)
        #expect(SystemHotkeyProvider.carbonModifiers(HotKey.shift) == 512)
        #expect(SystemHotkeyProvider.carbonModifiers(HotKey.option) == 2048)
        #expect(SystemHotkeyProvider.carbonModifiers(HotKey.control) == 4096)
        #expect(SystemHotkeyProvider.carbonModifiers(HotKey.command | HotKey.control) == 256 + 4096)
        #expect(SystemHotkeyProvider.carbonModifiers(0) == 0)
    }
}

private final class LockedUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [StateUpdate] = []
    func add(_ update: StateUpdate) { lock.withLock { items.append(update) } }
    var count: Int { lock.withLock { items.count } }
}

private final class FakeWatch: FolderWatch, @unchecked Sendable {
    let path: String
    private let onCancel: @Sendable (String) -> Void
    init(path: String, onCancel: @escaping @Sendable (String) -> Void) {
        self.path = path
        self.onCancel = onCancel
    }
    func cancel() { onCancel(path) }
}

private final class FakeWatcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([FolderKeys.Change]) -> Void] = [:]
    private var cancelledPaths: [String] = []
    var failingPath: String?

    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        if path == failingPath { throw SourceError.unavailable("folder „\(path)” nie istnieje") }
        lock.withLock { handlers[path] = onChanges }
        return FakeWatch(path: path) { [weak self] p in self?.lock.withLock { self?.cancelledPaths.append(p) } }
    }

    func deliver(_ path: String, _ changes: [FolderKeys.Change]) { lock.withLock { handlers[path] }?(changes) }
    var cancelled: [String] { lock.withLock { cancelledPaths.sorted() } }
}

@Suite struct FolderSourceTests {
    @Test func snapshotStartsAtSequenceZero() async {
        let source = FolderSource(folders: ["t-a": "/tmp/a"], watcher: FakeWatcher())
        #expect(source.provides == ["folder.*"])
        let value = await source.snapshot()["folder.t-a.last"]
        #expect(value == .string(FolderKeys.encode(sequence: 0, changes: [])))
    }

    @Test func eachBatchGetsItsOwnNumberEvenWhenIdentical() async throws {
        let watcher = FakeWatcher()
        let source = FolderSource(folders: ["t-a": "/tmp/a"], watcher: watcher)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        let change = FolderKeys.Change(path: "/tmp/a/x.txt", kind: .modified)

        watcher.deliver("/tmp/a", [change])
        watcher.deliver("/tmp/a", [change])
        let first = await iterator.next()?.values["folder.t-a.last"]
        let second = await iterator.next()?.values["folder.t-a.last"]
        #expect(first != nil && first != second)             // inaczej dedupe w StateStore połknąłby drugą zmianę
        guard case .string(let text)? = second, let parsed = FolderKeys.parse(text) else { Issue.record("zła wartość"); return }
        #expect(parsed.sequence == 2)
        #expect(parsed.changes == [change])
    }

    @Test func emptyBatchIsIgnored() async throws {
        let watcher = FakeWatcher()
        let source = FolderSource(folders: ["t-a": "/tmp/a"], watcher: watcher)
        let log = LockedUpdates()
        try await source.start { log.add($0) }
        watcher.deliver("/tmp/a", [])
        #expect(log.count == 0)
        #expect(await source.snapshot()["folder.t-a.last"] == .string(FolderKeys.encode(sequence: 0, changes: [])))
    }

    @Test func foldersAreIndependent() async throws {
        let watcher = FakeWatcher()
        let source = FolderSource(folders: ["t-a": "/tmp/a", "t-b": "/tmp/b"], watcher: watcher)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        watcher.deliver("/tmp/b", [.init(path: "/tmp/b/f", kind: .added)])
        let update = await iterator.next()
        #expect(update?.values.keys.map(\.raw) == ["folder.t-b.last"])
    }

    @Test func failingFolderCancelsAlreadyStartedWatchesAndReportsUnavailable() async {
        let watcher = FakeWatcher()
        watcher.failingPath = "/tmp/b"
        let source = FolderSource(folders: ["t-a": "/tmp/a", "t-b": "/tmp/b"], watcher: watcher)
        await #expect(throws: SourceError.unavailable("folder „/tmp/b” nie istnieje")) {
            try await source.start { _ in }
        }
        #expect(watcher.cancelled == ["/tmp/a"])
    }

    @Test func stopCancelsEveryWatchOnce() async throws {
        let watcher = FakeWatcher()
        let source = FolderSource(folders: ["t-a": "/tmp/a", "t-b": "/tmp/b"], watcher: watcher)
        try await source.start { _ in }
        await source.stop()
        await source.stop()
        #expect(watcher.cancelled == ["/tmp/a", "/tmp/b"])
    }
}

@Suite struct TimeSourceGateTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private final class NoEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
        func start(onChange: @escaping @Sendable () -> Void) {}
        func stop() {}
    }

    @Test func gateFailureBlocksStartAndCanAskForRetry() async {
        let retries = Counter()
        let source = TimeSource(
            id: "sun", schedules: [:], environment: NoEnvironment(), requires: [.location],
            gate: { retry in
                retry()
                throw SourceError.unavailable("oczekiwanie na zgodę na lokalizację")
            })
        source.setRetryHandler { retries.add() }
        #expect(source.id == "sun")
        #expect(source.provides == ["sun.*"])
        #expect(source.requires == [.location])
        await #expect(throws: SourceError.unavailable("oczekiwanie na zgodę na lokalizację")) { try await source.start { _ in } }
        #expect(retries.count == 1)
    }

    @Test func keysUseTheSourceId() async {
        let source = TimeSource(id: "sun", schedules: ["t-a": TimeSchedule(unit: .daily)], environment: NoEnvironment())
        #expect(await source.snapshot() == [StateKey("sun.t-a.count"): .int(0)])
        #expect(TimeSource.key("t-a", source: "sun") == "sun.t-a.count")
        #expect(TimeSource.key("t-a") == "time.t-a.count")
    }
}

@Suite struct FolderChangeClassifierTests {
    private let file = FolderChangeClassifier.isFile
    private let created = FolderChangeClassifier.created
    private let modified = FolderChangeClassifier.modified
    private let removed = FolderChangeClassifier.removed
    private let renamed = FolderChangeClassifier.renamed

    @Test func createdFileIsAdded() {
        let c = FolderChangeClassifier()
        #expect(c.classify(path: "/a", flags: file | created, exists: true) == .added)
    }

    @Test func staleCreatedFlagOnKnownPathMeansModified() {
        let c = FolderChangeClassifier()
        _ = c.classify(path: "/a", flags: file | created, exists: true)
        #expect(c.classify(path: "/a", flags: file | created | modified, exists: true) == .modified)
        #expect(c.classify(path: "/a", flags: file | modified, exists: true) == .modified)
    }

    @Test func removedFileIsRemovedAndForgotten() {
        let c = FolderChangeClassifier()
        _ = c.classify(path: "/a", flags: file | created, exists: true)
        #expect(c.classify(path: "/a", flags: file | created | removed, exists: false) == .removed)
        #expect(c.classify(path: "/a", flags: file | created, exists: true) == .added)     // utworzony od nowa
    }

    @Test func savingAnExistingDocumentThroughARenameIsAModification() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("sub/raport.txt"))
        let real = FolderTarget.realPath(dir.path)                                           // FSEvents podaje ścieżki rzeczywiste
        let c = FolderChangeClassifier()
        c.seedExisting(in: real)
        #expect(c.classify(path: real + "/sub/raport.txt", flags: file | renamed, exists: true) == .modified)
        #expect(c.classify(path: real + "/nowy.txt", flags: file | renamed, exists: true) == .added)
    }

    @Test func renameAwayIsRemovedAndRenameInIsAdded() {
        let c = FolderChangeClassifier()
        #expect(c.classify(path: "/new", flags: file | renamed, exists: true) == .added)
        #expect(c.classify(path: "/old", flags: file | renamed, exists: false) == .removed)
    }

    @Test func directoriesAndUnrelatedFlagsAreIgnored() {
        let c = FolderChangeClassifier()
        #expect(c.classify(path: "/d", flags: created, exists: true) == nil)                // brak flagi pliku
        #expect(c.classify(path: "/a", flags: file, exists: true) == nil)                   // np. tylko zmiana atrybutów
    }

    @Test func modifiedWithoutHistoryIsModified() {
        #expect(FolderChangeClassifier().classify(path: "/a", flags: file | modified, exists: true) == .modified)
    }
}
