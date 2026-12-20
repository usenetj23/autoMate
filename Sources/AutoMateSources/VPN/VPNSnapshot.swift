import AutoMateCore

public enum VPNKind: String, Sendable, Equatable {
    case l2tp, ikev2, wireguard, other

    /// Rozpoznaje rodzaj po typach interfejsu usługi z SystemConfiguration,
    /// np. (`PPP`, `L2TP`) albo (`VPN`, `com.wireguard.macos`).
    public init(interfaceType: String, subtype: String?) {
        switch (interfaceType, subtype) {
        case ("PPP", "L2TP"): self = .l2tp
        case ("IPSec", _): self = .ikev2
        case ("VPN", let sub?) where sub.contains("wireguard"): self = .wireguard
        default: self = .other
        }
    }
}

public enum VPNConnectionState: Sendable, Equatable {
    case disconnected, connecting, connected, disconnecting
}

public struct VPNServiceStatus: Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: VPNKind
    public let state: VPNConnectionState
    /// Interfejs sieciowy tunelu (np. `ppp0`), jeśli system go zna.
    public let interface: String?

    public init(id: String, name: String, kind: VPNKind, state: VPNConnectionState, interface: String?) {
        self.id = id
        self.name = name
        self.kind = kind
        self.state = state
        self.interface = interface
    }
}

public struct VPNSnapshot: Sendable, Equatable {
    public let services: [VPNServiceStatus]
    /// Interfejs, którym idzie domyślny ruch IPv4 (`PrimaryInterface`).
    public let primaryInterface: String?

    public init(services: [VPNServiceStatus], primaryInterface: String?) {
        self.services = services
        self.primaryInterface = primaryInterface
    }
}

/// Czysta funkcja: migawka VPN → klucze stanu `vpn.*`.
enum VPNStateMapper {
    static let allKeys: Set<StateKey> = [
        "vpn.connected", "vpn.active", "vpn.connecting",
        "vpn.kind", "vpn.interfaces", "vpn.full_tunnel",
    ]

    /// Zwraca zawsze komplet kluczy (`allKeys`) — zbiory bywają puste, ale klucze nie znikają.
    static func state(from snapshot: VPNSnapshot) -> [StateKey: StateValue] {
        let connected = snapshot.services.filter { $0.state == .connected }
        let transitional = snapshot.services.filter { $0.state == .connecting || $0.state == .disconnecting }

        return [
            "vpn.connected": .bool(!connected.isEmpty),
            "vpn.active": .set(Set(connected.map(\.name))),
            "vpn.connecting": .set(Set(transitional.map(\.name))),
            "vpn.kind": .set(Set(connected.map(\.kind.rawValue))),
            "vpn.interfaces": .set(Set(connected.compactMap(\.interface))),
            "vpn.full_tunnel": .bool(
                snapshot.primaryInterface.map { primary in connected.contains { $0.interface == primary } } ?? false
            ),
        ]
    }
}
