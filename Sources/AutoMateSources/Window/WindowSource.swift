import AutoMateCore

public struct WindowSnapshot: Sendable, Equatable {
    /// Tytuł aktywnego okna aplikacji na wierzchu; `nil`, gdy brak okna lub tytułu.
    public var title: String?

    public init(title: String?) { self.title = title }
}

/// Granica z systemem (Accessibility API).
public protocol WindowProviding: Sendable {
    /// Rzuca `SourceError.denied(.accessibility)`, gdy proces nie ma zgody.
    func requestAccess() throws
    func snapshot() -> WindowSnapshot
    func start(onChange: @escaping @Sendable () -> Void) throws
    func stop()
}

enum WindowStateMapper {
    static let allKeys: Set<StateKey> = ["window.title"]

    static func state(from snapshot: WindowSnapshot) -> [StateKey: StateValue] {
        snapshot.title.map { ["window.title": .string($0)] } ?? [:]
    }
}

/// Źródło `window.title`: tytuł aktywnego okna aplikacji na wierzchu. Wymaga zgody Accessibility;
/// bez niej status to `denied:accessibility`. Tytuły bywają wrażliwe (strony, dokumenty), więc
/// źródło startuje tylko wtedy, gdy jakaś reguła żąda `window.title`.
public final class WindowSource: EventSource {
    public static var knownKeys: Set<StateKey> { WindowStateMapper.allKeys }

    public let id = "window"
    public let provides: Set<StateKey> = ["window.*"]
    public let requires: Set<Permission> = [.accessibility]
    public let debounce: Duration

    private let provider: any WindowProviding

    public init(provider: any WindowProviding, debounce: Duration = .milliseconds(300)) {
        self.provider = provider
        self.debounce = debounce
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        try provider.requestAccess()
        let provider = self.provider
        try provider.start {
            let state = WindowStateMapper.state(from: provider.snapshot())
            emit(StateUpdate(set: state, removing: WindowStateMapper.allKeys.subtracting(state.keys)))
        }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] {
        WindowStateMapper.state(from: provider.snapshot())
    }
}
