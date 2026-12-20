import AutoMateTriggers
import Foundation

/// Stan aplikacji współdzielony przez demona i GUI (`state.json`).
public struct AppState: Codable, Sendable, Equatable {
    public var paused = false
    public var verbose = false
    public var lastRuns: [UUID: TriggerRun] = [:]

    public init(paused: Bool = false, verbose: Bool = false, lastRuns: [UUID: TriggerRun] = [:]) {
        self.paused = paused
        self.verbose = verbose
        self.lastRuns = lastRuns
    }

    private enum CodingKeys: String, CodingKey { case paused, verbose, lastRuns }

    /// Tolerancyjnie: zły wpis lub pole gubi tylko siebie, a nie `paused` i `verbose`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = (try? container.decodeIfPresent(Bool.self, forKey: .paused)) ?? false
        verbose = (try? container.decodeIfPresent(Bool.self, forKey: .verbose)) ?? false
        lastRuns = Self.decodeRuns(from: container)
    }

    /// `[UUID: TriggerRun]` koduje się jako lista naprzemienna: klucz, wartość, klucz, wartość…
    private static func decodeRuns(from container: KeyedDecodingContainer<CodingKeys>) -> [UUID: TriggerRun] {
        guard var list = try? container.nestedUnkeyedContainer(forKey: .lastRuns) else { return [:] }
        var runs: [UUID: TriggerRun] = [:]
        while !list.isAtEnd {
            guard let key = try? list.decode(Lossy<UUID>.self), let run = try? list.decode(Lossy<TriggerRun>.self) else {
                break
            }
            if let id = key.value, let value = run.value { runs[id] = value }
        }
        return runs
    }
}

/// Dekodowanie, które przesuwa się dalej także po złym elemencie listy.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// Odczyt i atomowy zapis `state.json` (tryb 0600). Uszkodzony lub brakujący plik to stan domyślny.
public struct AppStateStore: Sendable {
    private let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> AppState {
        guard let data = try? Data(contentsOf: url),
            let state = try? JSONDecoder().decode(AppState.self, from: data)
        else { return AppState() }
        return state
    }

    public func save(_ state: AppState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try AtomicFileWriter.write(try encoder.encode(state), to: url)
    }
}
