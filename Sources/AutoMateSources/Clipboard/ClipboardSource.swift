import Foundation
import AutoMateCore

/// Rodzaj danych w schowku; surowa wartość trafia do skrótu jako szczegół.
public enum ClipboardContentKind: String, CaseIterable, Sendable { case text, link, image, file, other }

/// Jedna kopia: rodzaj, aplikacja na wierzchu w chwili wykrycia (przybliżenie źródła) i opcjonalnie treść.
public struct ClipboardCopy: Equatable, Sendable {
    public var kind: ClipboardContentKind
    public var appID: String
    public var appName: String
    public var text: String?
    public init(kind: ClipboardContentKind, appID: String = "", appName: String = "", text: String? = nil) {
        self.kind = kind
        self.appID = appID
        self.appName = appName
        self.text = text
    }

    /// `rodzaj\tbundle id\tnazwa[\ttreść]`; treść jest ostatnia, więc może zawierać tabulatory.
    public var encoded: String {
        let name = appName.replacingOccurrences(of: "\t", with: " ")
        return "\(kind.rawValue)\t\(appID)\t\(name)" + (text.map { "\t\($0)" } ?? "")
    }

    public static func decode(_ encoded: String) -> ClipboardCopy? {
        let parts = encoded.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let kind = ClipboardContentKind(rawValue: parts[0]) else { return nil }
        return ClipboardCopy(kind: kind, appID: parts[1], appName: parts[2], text: parts.count == 4 ? parts[3] : nil)
    }
}

/// Granica z systemem: schowek i aplikacja na wierzchu. Asynchroniczna, bo `NSPasteboard` wolno czytać tylko na głównym wątku.
public protocol ClipboardProviding: Sendable {
    /// Licznik zmian schowka; jego odczyt nie dotyka treści.
    func changeCount() async -> Int
    /// Bieżąca zawartość; `nil`, gdy schowek jest pusty albo kopia jest oznaczona jako poufna, chwilowa lub automatyczna.
    /// Treść wolno odczytać tylko przy `includingText`.
    func current(includingText: Bool) async -> ClipboardCopy?
}

/// `clipboard.count` (kopie od startu źródła) i `clipboard.last` (`ClipboardCopy` ostatniej).
///
/// Wyjątek od zakazu odpytywania: system nie powiadamia o zmianie schowka. Co `interval` czytany jest sam licznik zmian,
/// i tylko gdy istnieje taki wyzwalacz. `debounce` scala serię kopii w jedno zdarzenie z ostatnią z nich.
/// Treść nigdy nie trafia do dziennika zmian stanu (`StateChangeLogger` ukrywa `clipboard.last`).
public final class ClipboardSource: EventSource, @unchecked Sendable {
    public static let countKey: StateKey = "clipboard.count"
    public static let lastKey: StateKey = "clipboard.last"
    public static let interval: Duration = .seconds(1)
    static let tolerance: Duration = .milliseconds(200)
    /// Dłuższa treść jest ucinana, żeby skopiowany plik logu nie krążył po stanie i wejściach skrótów.
    public static let maxTextLength = 100_000

    public let id = "clipboard"
    public let provides: Set<StateKey> = ["clipboard.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let provider: any ClipboardProviding
    private let readsText: Bool
    private let clock: any Clock<Duration>

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var seen = 0
    private var count = 0
    private var last: String?
    private var loop: Task<Void, Never>?

    public init(
        provider: any ClipboardProviding, readsText: Bool, debounce: Duration = .milliseconds(500),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.provider = provider
        self.readsText = readsText
        self.debounce = debounce
        self.clock = clock
    }

    /// To, co było w schowku przed startem, nie jest nową kopią.
    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let baseline = await provider.changeCount()
        let clock = self.clock
        lock.withLock {
            self.emit = emit
            seen = baseline
            count = 0
            last = nil
            loop?.cancel()
            loop = makeLoop(on: clock)
        }
    }

    public func stop() async {
        lock.withLock {
            loop?.cancel()
            loop = nil
            emit = nil
            last = nil                                    // treść nie zostaje w pamięci dłużej, niż jest potrzebna
        }
    }

    public func snapshot() async -> [StateKey: StateValue] { lock.withLock { state } }

    /// Wołane pod `lock`.
    private var state: [StateKey: StateValue] {
        var values: [StateKey: StateValue] = [Self.countKey: .int(count)]
        if let last { values[Self.lastKey] = .string(last) }
        return values
    }

    /// Termin liczony przed odczytem (jak w `IntermezzoSource`), bez nadrabiania po uśpieniu.
    private func makeLoop<C: Clock>(on clock: C) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: Self.interval)
        return Task { [weak self, deadline] in
            var next = deadline
            while !Task.isCancelled {
                do { try await clock.sleep(until: next, tolerance: Self.tolerance) } catch { return }
                next = max(next.advanced(by: Self.interval), clock.now)
                guard let source = self else { return }
                await source.tick()
            }
        }
    }

    private func tick() async {
        let change = await provider.changeCount()
        guard lock.withLock({ emit != nil && change != seen }) else { return }
        // Poza blokadą: treść z telefonu (wspólny schowek) może się pobierać kilka sekund.
        let copy = await provider.current(includingText: readsText)
        // Schowek zmienił się w trakcie odczytu: rodzaj i treść mogą być z różnych kopii (także z poufnej). Następny odczyt rozstrzygnie.
        guard await provider.changeCount() == change else { return }
        lock.withLock {
            // `Task.isCancelled`: źródło mogło w tym czasie stanąć i ruszyć od nowa z inną bazą.
            guard let emit, !Task.isCancelled else { return }
            seen = change
            guard var copy else { return }
            copy.text = readsText ? copy.text.map { String($0.prefix(Self.maxTextLength)) } : nil
            count += 1
            last = copy.encoded
            emit(StateUpdate(set: state))
        }
    }
}
