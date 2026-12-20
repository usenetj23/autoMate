import AutoMateCore

public struct PowerSnapshot: Sendable, Equatable {
    public enum Source: String, Sendable { case ac, battery, ups }

    public var source: Source
    public var isCharging: Bool
    /// Poziom baterii 0–100; `nil` na komputerze bez baterii.
    public var batteryLevel: Int?
    public var lowPowerMode: Bool

    public init(source: Source, isCharging: Bool, batteryLevel: Int?, lowPowerMode: Bool) {
        self.source = source
        self.isCharging = isCharging
        self.batteryLevel = batteryLevel
        self.lowPowerMode = lowPowerMode
    }
}

/// Granica z systemem: odczyt stanu zasilania i powiadomienia o zmianach.
public protocol PowerProviding: Sendable {
    func snapshot() -> PowerSnapshot
    /// `onChange` wołane po każdej zmianie źródła zasilania, poziomu lub trybu oszczędzania energii.
    func start(onChange: @escaping @Sendable () -> Void) throws
    func stop()
}

enum PowerStateMapper {
    static let allKeys: Set<StateKey> = [
        "power.source", "power.on_battery", "power.charging", "power.battery_level", "power.low_power_mode",
    ]

    static func state(from snapshot: PowerSnapshot) -> [StateKey: StateValue] {
        var state: [StateKey: StateValue] = [
            "power.source": .string(snapshot.source.rawValue),
            "power.on_battery": .bool(snapshot.source == .battery),
            "power.charging": .bool(snapshot.isCharging),
            "power.low_power_mode": .bool(snapshot.lowPowerMode),
        ]
        if let level = snapshot.batteryLevel { state["power.battery_level"] = .int(level) }
        return state
    }
}
