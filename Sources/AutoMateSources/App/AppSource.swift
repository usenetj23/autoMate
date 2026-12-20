import AutoMateCore

public struct AppSnapshot: Sendable, Equatable {
    public var frontmostBundleID: String?
    public var frontmostName: String?
    /// Identyfikatory pakietów zwykłych (niewidocznych w Docku pomijamy) uruchomionych aplikacji.
    public var running: Set<String>
    /// Wszystkie uruchomione aplikacje z identyfikatorem, także bez ikony w Docku (paski menu, agenci).
    public var runningAll: Set<String>

    /// `runningAll == nil`: tylko aplikacje z `running`.
    public init(frontmostBundleID: String?, frontmostName: String?, running: Set<String>, runningAll: Set<String>? = nil) {
        self.frontmostBundleID = frontmostBundleID
        self.frontmostName = frontmostName
        self.running = running
        self.runningAll = runningAll ?? running
    }
}

/// Granica z systemem: aplikacja na wierzchu i lista uruchomionych (bez uprawnień TCC).
public protocol AppProviding: Sendable {
    func snapshot() -> AppSnapshot
    func start(onChange: @escaping @Sendable () -> Void) throws
    func stop()
}

enum AppStateMapper {
    static let allKeys: Set<StateKey> = ["app.frontmost.bundle_id", "app.frontmost.name", "app.running", "app.running_all"]

    static func state(from snapshot: AppSnapshot) -> [StateKey: StateValue] {
        var state: [StateKey: StateValue] = [
            "app.running": .set(snapshot.running), "app.running_all": .set(snapshot.runningAll),
        ]
        if let id = snapshot.frontmostBundleID { state["app.frontmost.bundle_id"] = .string(id) }
        if let name = snapshot.frontmostName { state["app.frontmost.name"] = .string(name) }
        return state
    }
}

/// Źródło `app.*`: `frontmost.bundle_id`, `frontmost.name` (gdy jakaś aplikacja jest na wierzchu),
/// `running` (zbiór identyfikatorów aplikacji z ikoną w Docku) i `running_all` (wszystkie z identyfikatorem). Tytułów okien nie czyta (to wymagałoby Accessibility).
public final class AppSource: EventSource {
    public static var knownKeys: Set<StateKey> { AppStateMapper.allKeys }

    public let id = "app"
    public let provides: Set<StateKey> = ["app.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let provider: any AppProviding

    /// Krótki debounce: szybkie przełączanie Cmd-Tab nie ma wyzwalać reguł na każdym kroku.
    public init(provider: any AppProviding, debounce: Duration = .milliseconds(300)) {
        self.provider = provider
        self.debounce = debounce
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let provider = self.provider
        try provider.start {
            let state = AppStateMapper.state(from: provider.snapshot())
            emit(StateUpdate(set: state, removing: AppStateMapper.allKeys.subtracting(state.keys)))
        }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] {
        AppStateMapper.state(from: provider.snapshot())
    }
}
