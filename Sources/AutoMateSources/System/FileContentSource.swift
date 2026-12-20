import Foundation
import AutoMateCore

/// Plik i warunek na jego treść. Warunek to domknięcie, bo wzorce tekstu żyją w warstwie wyzwalaczy.
public struct FileContentRule: Sendable {
    public let path: String
    public let matches: @Sendable (String) -> Bool
    public init(path: String, matches: @escaping @Sendable (String) -> Bool) {
        self.path = path
        self.matches = matches
    }
}

public protocol FileReading: Sendable {
    /// Początek pliku jako tekst (najwyżej `FileContentSource.maxBytes`); `nil`, gdy pliku nie ma albo nie da się go odczytać.
    func readText(atPath path: String) -> String?
}

public struct SystemFileReader: FileReading {
    public init() {}

    public func readText(atPath path: String) -> String? {
        // Tylko zwykły plik: otwarcie FIFO albo zawieszonego wolumenu sieciowego zablokowałoby cały łańcuch rejestru źródeł.
        guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: FileContentSource.maxBytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// `filecontent.<nazwa>.matches`: czy początek pliku (do 1 MiB) spełnia warunek wyzwalacza.
/// Zdarzeniowo: FSEvents na pliku (`FolderWatching`, jak wyzwalacz folderu), a treść jest czytana dopiero po zmianie.
/// Plik, którego nie ma lub nie da się odczytać, nie pasuje. Lista plików jest stała (zmiana = nowe źródło).
public final class FileContentSource: EventSource, @unchecked Sendable {
    public static let maxBytes = 1_048_576

    public let id = "filecontent"
    public let provides: Set<StateKey> = ["filecontent.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .milliseconds(200)

    private let rules: [String: FileContentRule]
    private let watcher: any FolderWatching
    private let reader: any FileReading
    private let lock = NSLock()
    private var current: [String: Bool] = [:]
    private var watches: [any FolderWatch] = []

    public static func key(_ name: String) -> StateKey { StateKey("filecontent.\(name).matches") }

    public init(rules: [String: FileContentRule], watcher: any FolderWatching, reader: any FileReading = SystemFileReader()) {
        self.rules = rules
        self.watcher = watcher
        self.reader = reader
    }

    private func evaluate(_ rule: FileContentRule) -> Bool {
        reader.readText(atPath: rule.path).map(rule.matches) ?? false
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        if rules.isEmpty { return }
        let initial = rules.mapValues(evaluate)                     // odczyt poza `lock`
        lock.withLock { current = initial }
        var started: [any FolderWatch] = []
        do {
            for (name, rule) in rules.sorted(by: { $0.key < $1.key }) {
                started.append(try watcher.watch(path: rule.path) { [weak self] _ in
                    guard let self else { return }
                    let matches = self.evaluate(rule)
                    let changed = self.lock.withLock { () -> Bool in
                        defer { self.current[name] = matches }
                        return self.current[name] != matches
                    }
                    if changed { emit(StateUpdate(set: [Self.key(name): .bool(matches)])) }
                })
            }
        } catch {
            started.forEach { $0.cancel() }
            throw error
        }
        lock.withLock { watches = started }
    }

    public func stop() async {
        let old = lock.withLock { defer { watches = [] }; return watches }
        old.forEach { $0.cancel() }
    }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: current.map { (Self.key($0.key), .bool($0.value)) }) }
    }
}
