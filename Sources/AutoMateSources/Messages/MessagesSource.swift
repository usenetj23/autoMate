import Foundation
import AutoMateCore

/// Wiadomość przychodząca (SMS albo iMessage) odczytana z `chat.db`.
public struct IncomingMessage: Equatable, Sendable {
    public var rowID: Int64
    /// Identyfikator nadawcy z bazy: numer telefonu (`+48…`) albo adres e-mail.
    public var sender: String
    public var text: String
    public init(rowID: Int64, sender: String, text: String) {
        self.rowID = rowID
        self.sender = sender
        self.text = text
    }
}

/// Jedna partia odczytu: wiadomości z tekstem i znacznik, do którego baza została przejrzana (także wiersze bez tekstu).
public struct MessageBatch: Equatable, Sendable {
    public var messages: [IncomingMessage]
    /// Największy przejrzany numer wiersza; następny odczyt zaczyna się za nim.
    public var scannedThrough: Int64
    /// `false`: partia była pełna, za znacznikiem mogą być kolejne wiersze.
    public var isComplete: Bool
    public init(messages: [IncomingMessage], scannedThrough: Int64, isComplete: Bool) {
        self.messages = messages
        self.scannedThrough = scannedThrough
        self.isComplete = isComplete
    }
}

/// Granica z systemem: baza wiadomości. Błędy to `SourceError` (`denied(.fullDiskAccess)`, `unavailable`).
public protocol MessagesProviding: Sendable {
    /// Największy numer wiersza w bazie (punkt odniesienia przy starcie: istniejące wiadomości nie są ogłaszane).
    func latestRowID() throws -> Int64
    /// Przychodzące wiadomości tekstowe nowsze niż `rowID`, od najstarszej (bez własnych, reakcji i zdarzeń grupy), jedna partia.
    func incoming(after rowID: Int64) throws -> MessageBatch
}

/// `messages.count` (licznik wiadomości od startu źródła) i `messages.last` (`nadawca\ttreść` ostatniej).
/// Zdarzeniowo: FSEvents na folderze Wiadomości, bez odpytywania. Wymaga Pełnego dostępu do dysku.
/// Treść nigdy nie trafia do dziennika zmian stanu (zob. `StateChangeLogger`): klucz `messages.last` jest w nim ukryty.
public final class MessagesSource: EventSource, @unchecked Sendable {
    public static let countKey = StateKey("messages.count")
    public static let lastKey = StateKey("messages.last")
    public static let defaultDirectory = ("~/Library/Messages" as NSString).expandingTildeInPath

    public let id = "messages"
    public let provides: Set<StateKey> = ["messages.*"]
    public let requires: Set<Permission> = [.fullDiskAccess]
    public let debounce: Duration = .milliseconds(300)

    private let provider: any MessagesProviding
    private let watcher: any FolderWatching
    private let directory: String
    private let lock = NSLock()
    private var lastRow: Int64 = 0
    private var count = 0
    private var last: String?
    private var watch: (any FolderWatch)?

    public init(provider: any MessagesProviding, watcher: any FolderWatching, directory: String = MessagesSource.defaultDirectory) {
        self.provider = provider
        self.watcher = watcher
        self.directory = directory
    }

    /// `nadawca\ttreść`: treść może zawierać tabulatory, więc nadawcę odcina się przy pierwszym.
    public static func encode(_ message: IncomingMessage) -> String { "\(message.sender)\t\(message.text)" }

    public static func decode(_ encoded: String) -> (sender: String, text: String) {
        guard let tab = encoded.firstIndex(of: "\t") else { return ("", encoded) }
        return (String(encoded[..<tab]), String(encoded[encoded.index(after: tab)...]))
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let baseline = try provider.latestRowID()
        lock.withLock { lastRow = baseline; count = 0; last = nil }
        let started = try watcher.watch(path: directory) { [weak self] _ in
            guard let self, let update = self.poll() else { return }
            emit(update)
        }
        lock.withLock { watch = started }
    }

    /// Nowe wiadomości od ostatniego znacznika; cała operacja pod blokadą, żeby dwa zdarzenia FSEvents nie policzyły ich podwójnie.
    /// Partie czytane do skutku (z limitem), żeby zaległe wiadomości nie czekały na kolejne zdarzenie FSEvents.
    static let maxBatchesPerPoll = 25

    private func poll() -> StateUpdate? {
        lock.withLock {
            var messages: [IncomingMessage] = []
            for _ in 0..<Self.maxBatchesPerPoll {
                guard let batch = try? provider.incoming(after: lastRow) else { break }
                messages += batch.messages
                let advanced = batch.scannedThrough > lastRow
                lastRow = max(lastRow, batch.scannedThrough, batch.messages.map(\.rowID).max() ?? lastRow)
                if batch.isComplete || !advanced { break }
            }
            guard let newest = messages.last else { return nil }
            count += messages.count
            last = Self.encode(newest)
            return StateUpdate(set: [Self.countKey: .int(count), Self.lastKey: .string(Self.encode(newest))])
        }
    }

    public func stop() async {
        let old = lock.withLock { defer { watch = nil }; return watch }
        old?.cancel()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock {
            var values: [StateKey: StateValue] = [Self.countKey: .int(count)]
            if let last { values[Self.lastKey] = .string(last) }
            return values
        }
    }
}
