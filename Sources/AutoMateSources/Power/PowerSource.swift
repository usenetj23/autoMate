import AutoMateCore

/// Źródło `power.*`: `source` (`ac|battery|ups`), `on_battery`, `charging`, `battery_level`
/// (tylko gdy jest bateria) i `low_power_mode`. Bez uprawnień TCC.
public final class PowerSource: EventSource {
    /// Wszystkie klucze, które źródło może opublikować (do walidacji konfiguracji).
    public static var knownKeys: Set<StateKey> { PowerStateMapper.allKeys }

    public let id = "power"
    public let provides: Set<StateKey> = ["power.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let provider: any PowerProviding

    /// Poziom baterii zmienia się co procent, więc krótki debounce scala serie powiadomień.
    public init(provider: any PowerProviding, debounce: Duration = .milliseconds(500)) {
        self.provider = provider
        self.debounce = debounce
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let provider = self.provider
        try provider.start { emit(Self.update(from: provider.snapshot())) }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] {
        PowerStateMapper.state(from: provider.snapshot())
    }

    private static func update(from snapshot: PowerSnapshot) -> StateUpdate {
        let state = PowerStateMapper.state(from: snapshot)
        return StateUpdate(set: state, removing: PowerStateMapper.allKeys.subtracting(state.keys))
    }
}
