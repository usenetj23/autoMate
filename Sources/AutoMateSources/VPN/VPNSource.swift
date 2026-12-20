import AutoMateCore

/// Źródło `vpn.*`: połączenie i rozłączenie z VPN (wbudowane L2TP/IKEv2 oraz WireGuard
/// zarejestrowany jako usługa systemowa).
///
/// Klucze: `vpn.connected`, `vpn.active` (nazwy), `vpn.connecting`, `vpn.kind`,
/// `vpn.interfaces` (zbiór interfejsów połączonych tuneli), `vpn.full_tunnel`.
/// Komplet kluczy jest publikowany zawsze; zbiory bywają puste.
public final class VPNSource: EventSource {
    /// Wszystkie klucze, które źródło może opublikować (do walidacji konfiguracji).
    public static var knownKeys: Set<StateKey> { VPNStateMapper.allKeys }

    public let id = "vpn"
    public let provides: Set<StateKey> = ["vpn.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let provider: any VPNConnectionProviding

    /// Domyślne 750 ms: tunel wstaje etapami (status → adres → trasy), a rekonfiguracja sieci
    /// potrafi chwilowo zerwać i odtworzyć połączenie.
    public init(provider: any VPNConnectionProviding, debounce: Duration = .milliseconds(750)) {
        self.provider = provider
        self.debounce = debounce
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let provider = self.provider
        try provider.start {
            emit(Self.update(from: provider.snapshot()))
        }
    }

    public func stop() async {
        provider.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        VPNStateMapper.state(from: provider.snapshot())
    }

    private static func update(from snapshot: VPNSnapshot) -> StateUpdate {
        StateUpdate(set: VPNStateMapper.state(from: snapshot))
    }
}
