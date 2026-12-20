import AutoMateCore

public struct BluetoothDevice: Sendable, Hashable {
    public var name: String?
    public var address: String

    public init(name: String?, address: String) {
        self.name = name
        self.address = address
    }
}

public struct BluetoothSnapshot: Sendable, Equatable {
    /// Aktualnie połączone urządzenia spośród sparowanych.
    public var connected: [BluetoothDevice]

    public init(connected: [BluetoothDevice]) { self.connected = connected }
}

/// Granica z systemem: lista połączonych urządzeń i powiadomienia o zmianach.
public protocol BluetoothProviding: Sendable {
    func snapshot() -> BluetoothSnapshot
    /// Wszystkie sparowane urządzenia (także rozłączone), do wyboru w GUI.
    func pairedDevices() -> [BluetoothDevice]
    func start(onChange: @escaping @Sendable () -> Void) throws
    func stop()
}

enum BluetoothStateMapper {
    static let allKeys: Set<StateKey> = ["bluetooth.connected", "bluetooth.addresses", "bluetooth.count"]

    static func state(from snapshot: BluetoothSnapshot) -> [StateKey: StateValue] {
        [
            // Nazwy mogą się powtarzać (np. kilka identycznych myszy), więc adresy są kluczem jednoznacznym.
            "bluetooth.connected": .set(Set(snapshot.connected.map { $0.name ?? $0.address })),
            "bluetooth.addresses": .set(Set(snapshot.connected.map(\.address))),
            "bluetooth.count": .int(Set(snapshot.connected.map(\.address)).count),
        ]
    }
}

/// Źródło `bluetooth.*`: `connected` (zbiór nazw), `addresses` (zbiór adresów) i `count`.
/// Dotyczy sparowanych urządzeń; komplet kluczy jest publikowany zawsze.
public final class BluetoothSource: EventSource {
    public static var knownKeys: Set<StateKey> { BluetoothStateMapper.allKeys }

    public let id = "bluetooth"
    public let provides: Set<StateKey> = ["bluetooth.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let provider: any BluetoothProviding

    /// Urządzenia łączą się etapami i potrafią migać przy wybudzeniu, więc krótki debounce.
    public init(provider: any BluetoothProviding, debounce: Duration = .milliseconds(500)) {
        self.provider = provider
        self.debounce = debounce
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let provider = self.provider
        try provider.start { emit(StateUpdate(set: BluetoothStateMapper.state(from: provider.snapshot()))) }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] {
        BluetoothStateMapper.state(from: provider.snapshot())
    }
}
