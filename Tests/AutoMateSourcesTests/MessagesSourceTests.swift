import Foundation
import SQLite3
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakeWatcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([FolderKeys.Change]) -> Void] = [:]
    private(set) var cancelled = 0
    var failure: SourceError?

    private struct Watch: FolderWatch {
        let onCancel: @Sendable () -> Void
        func cancel() { onCancel() }
    }

    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        if let failure { throw failure }
        lock.withLock { handlers[path] = onChanges }
        return Watch { [weak self] in self?.lock.withLock { self?.cancelled += 1 } }
    }
    func touch(_ path: String) { lock.withLock { handlers[path] }?([.init(path: path, kind: .modified)]) }
    var watched: Set<String> { lock.withLock { Set(handlers.keys) } }
}

private final class Updates: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [StateUpdate] = []
    func append(_ update: StateUpdate) { lock.withLock { items.append(update) } }
    var last: StateUpdate? { lock.withLock { items.last } }
}

private final class FakeMessages: MessagesProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [IncomingMessage] = []
    var denied = false
    func add(_ id: Int64, _ sender: String, _ text: String) { lock.withLock { rows.append(IncomingMessage(rowID: id, sender: sender, text: text)) } }
    func latestRowID() throws -> Int64 {
        if denied { throw SourceError.denied(.fullDiskAccess) }
        return lock.withLock { rows.map(\.rowID).max() ?? 0 }
    }
    func incoming(after rowID: Int64) throws -> MessageBatch {
        if denied { throw SourceError.denied(.fullDiskAccess) }
        let found = lock.withLock { rows.filter { $0.rowID > rowID }.sorted { $0.rowID < $1.rowID } }
        return MessageBatch(messages: found, scannedThrough: found.last?.rowID ?? rowID, isComplete: true)
    }
}

/// Treść `attributedBody` (typedstream) składana ręcznie: nagłówek, klasa `NSString`, znacznik `+`, długość, tekst.
private func typedstream(_ text: String) -> Data {
    var bytes: [UInt8] = Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84]
    bytes += Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84]
    bytes += Array("NSObject".utf8) + [0x00, 0x85, 0x92, 0x84, 0x84, 0x84]
    bytes += Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
    let body = Array(text.utf8)
    if body.count < 0x80 { bytes.append(UInt8(body.count)) } else { bytes += [0x81, UInt8(body.count & 0xFF), UInt8(body.count >> 8)] }
    bytes += body + [0x86, 0x84, 0x02]
    bytes += Array("NSDictionary".utf8) + [0x00, 0x94, 0x84, 0x01, 0x69, 0x01, 0x92, 0x84, 0x96, 0x96, 0x1D]
    bytes += Array("__kIMMessagePartAttributeName".utf8) + [0x86, 0x86]
    return Data(bytes)
}

@Suite struct MessageBodyTests {
    @Test func decodesAShortAsciiBody() {
        #expect(MessageBody.decode(attributedBody: typedstream("Cześć, dzwonię")) == "Cześć, dzwonię")
    }

    @Test func decodesPolishAndEmojiByByteLengthNotCharacterCount() {
        let text = "Żółć gęślą jaźń 😀"
        #expect(text.utf8.count > text.count)
        #expect(MessageBody.decode(attributedBody: typedstream(text)) == text)
    }

    @Test func decodesABodyLongerThan127BytesWithTheExtendedLength() {
        let text = String(repeating: "abcdefghij", count: 40)
        #expect(MessageBody.decode(attributedBody: typedstream(text)) == text)
    }

    @Test func garbageAndTruncatedDataGiveNilNotACrash() {
        #expect(MessageBody.decode(attributedBody: Data()) == nil)
        #expect(MessageBody.decode(attributedBody: Data("brak klasy".utf8)) == nil)
        let truncated = typedstream("Dłuższy tekst do ucięcia").prefix(95)
        #expect(MessageBody.decode(attributedBody: Data(truncated)) == nil)
    }

    @Test func textColumnWinsAndTheBodyIsTheFallback() {
        #expect(MessageBody.text(column: "z kolumny", attributedBody: typedstream("z ciała")) == "z kolumny")
        #expect(MessageBody.text(column: nil, attributedBody: typedstream("z ciała")) == "z ciała")
        #expect(MessageBody.text(column: "  ", attributedBody: typedstream("z ciała")) == "z ciała")
        #expect(MessageBody.text(column: nil, attributedBody: nil) == nil)
    }
}

@Suite struct MessagesSourceTests {
    private let dir = "/tmp/Messages"

    private func make(_ provider: FakeMessages, _ watcher: FakeWatcher = FakeWatcher()) -> MessagesSource {
        MessagesSource(provider: provider, watcher: watcher, directory: dir)
    }

    @Test func existingMessagesAtStartAreNotAnnounced() async throws {
        let provider = FakeMessages()
        provider.add(10, "+48500100200", "stara")
        let source = make(provider)
        try await source.start { _ in }
        let snapshot = await source.snapshot()
        #expect(snapshot[MessagesSource.countKey] == .int(0))
        #expect(snapshot[MessagesSource.lastKey] == nil)
    }

    @Test func aNewMessageRaisesTheCounterAndPublishesSenderAndTextTogether() async throws {
        let provider = FakeMessages()
        let watcher = FakeWatcher()
        let source = make(provider, watcher)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        provider.add(11, "+48500100200", "Będę za 10 minut")
        watcher.touch(dir)
        let update = await iterator.next()
        #expect(update?.values[MessagesSource.countKey] == .int(1))
        #expect(update?.values[MessagesSource.lastKey] == .string("+48500100200\tBędę za 10 minut"))
    }

    @Test func severalMessagesInOneBatchCountEachAndTheNewestIsLast() async throws {
        let provider = FakeMessages()
        let watcher = FakeWatcher()
        let source = make(provider, watcher)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        provider.add(11, "a@x.pl", "pierwsza")
        provider.add(12, "a@x.pl", "druga")
        watcher.touch(dir)
        let update = await iterator.next()
        #expect(update?.values[MessagesSource.countKey] == .int(2))
        #expect(update?.values[MessagesSource.lastKey] == .string("a@x.pl\tdruga"))
        provider.add(13, "b@x.pl", "trzecia")
        watcher.touch(dir)
        #expect(await iterator.next()?.values[MessagesSource.countKey] == .int(3))
    }

    @Test func aTouchWithNothingNewEmitsNothing() async throws {
        let provider = FakeMessages()
        let watcher = FakeWatcher()
        let source = make(provider, watcher)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        watcher.touch(dir)                                                        // zmiana załącznika, nic nowego w bazie
        provider.add(11, "a@x.pl", "x")
        watcher.touch(dir)
        #expect(await iterator.next()?.values[MessagesSource.countKey] == .int(1))   // pierwszy emit to dopiero prawdziwa wiadomość
    }

    @Test func missingFullDiskAccessIsReportedAsDeniedAndWatchFailureAsUnavailable() async {
        let provider = FakeMessages()
        provider.denied = true
        await #expect(throws: SourceError.denied(.fullDiskAccess)) { try await make(provider).start { _ in } }
        let watcher = FakeWatcher()
        watcher.failure = .unavailable("brak folderu")
        await #expect(throws: SourceError.unavailable("brak folderu")) { try await make(FakeMessages(), watcher).start { _ in } }
    }

    @Test func watchesTheMessagesFolderAndStopCancels() async throws {
        let watcher = FakeWatcher()
        let source = make(FakeMessages(), watcher)
        try await source.start { _ in }
        #expect(watcher.watched == [dir])
        await source.stop()
        await source.stop()
        #expect(watcher.cancelled == 1)
    }
}

/// Dostawca na prawdziwym pliku SQLite w układzie `chat.db` (tylko kolumny, których używamy).
@Suite struct SystemMessagesProviderTests {
    private func database() throws -> (path: String, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("msg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("chat.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT, attributedBody BLOB, handle_id INTEGER,
                is_from_me INTEGER DEFAULT 0, item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0, date INTEGER DEFAULT 0);
            INSERT INTO handle (id) VALUES ('+48500100200'), ('ania@x.pl');
            """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        return (path, { try? FileManager.default.removeItem(at: dir) })
    }

    private func insert(_ path: String, text: String?, body: Data? = nil, handle: Int = 1, fromMe: Int = 0, itemType: Int = 0, associated: Int = 0) {
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO message (text, attributedBody, handle_id, is_from_me, item_type, associated_message_type) VALUES (?, ?, ?, ?, ?, ?)", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let text { sqlite3_bind_text(statement, 1, text, -1, transient) } else { sqlite3_bind_null(statement, 1) }
        if let body { body.withUnsafeBytes { _ = sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(body.count), transient) } } else { sqlite3_bind_null(statement, 2) }
        sqlite3_bind_int(statement, 3, Int32(handle)); sqlite3_bind_int(statement, 4, Int32(fromMe))
        sqlite3_bind_int(statement, 5, Int32(itemType)); sqlite3_bind_int(statement, 6, Int32(associated))
        sqlite3_step(statement)
    }

    @Test func returnsOnlyIncomingPlainMessagesNewerThanTheMarkerInOrder() throws {
        let (path, cleanup) = try database()
        defer { cleanup() }
        insert(path, text: "stara")                                              // 1
        insert(path, text: "moja", fromMe: 1)                                      // 2
        insert(path, text: "Polubił(a) „x”", associated: 2000)                     // 3: reakcja
        insert(path, text: "dołączył do grupy", itemType: 1)                       // 4: zdarzenie grupy
        insert(path, text: nil, body: nil)                                         // 5: sam załącznik
        insert(path, text: nil, body: typedstream("z ciała"), handle: 2)           // 6
        insert(path, text: "nowa", handle: 1)                                      // 7
        let provider = SystemMessagesProvider(path: path)
        #expect(try provider.latestRowID() == 7)
        let batch = try provider.incoming(after: 1)
        let messages = batch.messages
        #expect(batch.scannedThrough == 7 && batch.isComplete)
        #expect(messages.map(\.rowID) == [6, 7])
        #expect(messages.map(\.sender) == ["ania@x.pl", "+48500100200"])
        #expect(messages.map(\.text) == ["z ciała", "nowa"])
    }

    @Test func aFullBatchOfAttachmentsDoesNotStallTheSource() async throws {
        let (path, cleanup) = try database()
        defer { cleanup() }
        insert(path, text: "stara")                                              // 1: punkt odniesienia
        let watcher = FakeWatcher()
        let source = MessagesSource(provider: SystemMessagesProvider(path: path, batchLimit: 3), watcher: watcher, directory: "/m")
        let updates = Updates()
        try await source.start { updates.append($0) }
        for _ in 0..<7 { insert(path, text: nil, body: nil) }                      // 2–8: same załączniki (ponad dwie pełne partie)
        insert(path, text: "po załącznikach")                                      // 9
        watcher.touch("/m")
        #expect(updates.last?.values[MessagesSource.lastKey] == .string("+48500100200\tpo załącznikach"))
        for _ in 0..<4 { insert(path, text: "seria") }                             // 10–13: więcej niż jedna partia na raz
        watcher.touch("/m")
        #expect(updates.last?.values[MessagesSource.countKey] == .int(5))
        await source.stop()
    }

    @Test func aMissingFileIsUnavailableAndAnUnreadableOneIsDenied() throws {
        #expect(throws: SourceError.unavailable("brak bazy wiadomości")) { try SystemMessagesProvider(path: "/nie/ma/chat.db").latestRowID() }
        let (path, cleanup) = try database()
        defer { cleanup() }
        chmod(path, 0o000)
        #expect(throws: SourceError.denied(.fullDiskAccess)) { try SystemMessagesProvider(path: path).latestRowID() }
        chmod(path, 0o600)
    }
}
