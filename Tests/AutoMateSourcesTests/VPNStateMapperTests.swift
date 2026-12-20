import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("VPNStateMapper")
struct VPNStateMapperTests {
    private func keys(_ services: [VPNServiceStatus], primary: String? = nil) -> [StateKey: StateValue] {
        VPNStateMapper.state(from: VPNSnapshot(services: services, primaryInterface: primary))
    }

    @Test("brak usług: rozłączony, wszystkie zbiory puste")
    func noServices() {
        let state = keys([])
        #expect(state["vpn.connected"] == false)
        #expect(state["vpn.active"] == .set([]))
        #expect(state["vpn.connecting"] == .set([]))
        #expect(state["vpn.kind"] == .set([]))
        #expect(state["vpn.interfaces"] == .set([]))
        #expect(state["vpn.full_tunnel"] == false)
    }

    @Test("klucze są zawsze komplet: żaden nie znika, więc nie ma potrzeby usuwania")
    func keysAreAlwaysComplete() {
        #expect(Set(keys([]).keys) == VPNStateMapper.allKeys)
        #expect(Set(keys([.make("A", interface: "ppp0")]).keys) == VPNStateMapper.allKeys)
    }

    @Test("połączony L2TP: nazwa, rodzaj i interfejs")
    func connectedL2TP() {
        let state = keys([.make("VPN firmowy", kind: .l2tp, interface: "ppp0")], primary: "en8")
        #expect(state["vpn.connected"] == true)
        #expect(state["vpn.active"] == .set(["VPN firmowy"]))
        #expect(state["vpn.kind"] == .set(["l2tp"]))
        #expect(state["vpn.interfaces"] == .set(["ppp0"]))
        #expect(state["vpn.full_tunnel"] == false)       // ruch idzie przez en8: split tunnel
    }

    @Test("full tunnel, gdy interfejs VPN jest interfejsem głównym")
    func fullTunnel() {
        let state = keys([.make("WARSZTAT", kind: .wireguard, interface: "utun4")], primary: "utun4")
        #expect(state["vpn.full_tunnel"] == true)
    }

    @Test("łączenie i rozłączanie nie liczą się jako połączone, ale są raportowane")
    func transitionalStates() {
        let state = keys([
            .make("A", state: .connecting),
            .make("B", state: .disconnecting),
            .make("C", state: .disconnected),
        ])
        #expect(state["vpn.connected"] == false)
        #expect(state["vpn.active"] == .set([]))
        #expect(state["vpn.connecting"] == .set(["A", "B"]))
    }

    @Test("dwa równoległe połączenia: zbiory nazw, rodzajów i interfejsów (żaden nie ginie)")
    func twoConnections() {
        let state = keys([
            .make("WARSZTAT", kind: .wireguard, interface: "utun4"),
            .make("VPN firmowy", kind: .l2tp, interface: "ppp0"),
        ])
        #expect(state["vpn.active"] == .set(["WARSZTAT", "VPN firmowy"]))
        #expect(state["vpn.kind"] == .set(["wireguard", "l2tp"]))
        #expect(state["vpn.interfaces"] == .set(["utun4", "ppp0"]))
    }

    @Test("połączony tunel bez znanego interfejsu: pusty zbiór interfejsów")
    func connectedWithoutInterface() {
        let state = keys([.make("WARSZTAT", kind: .wireguard, interface: nil)])
        #expect(state["vpn.connected"] == true)
        #expect(state["vpn.interfaces"] == .set([]))
    }

    @Test("interfejsy rozłączonych usług nie są raportowane")
    func disconnectedInterfacesIgnored() {
        let state = keys([.make("A", state: .disconnected, interface: "ppp0")])
        #expect(state["vpn.interfaces"] == .set([]))
    }

    @Test("rozpoznawanie rodzaju z typów interfejsu SystemConfiguration",
          arguments: [
            ("PPP", "L2TP", VPNKind.l2tp),
            ("VPN", "com.wireguard.macos", VPNKind.wireguard),
            ("IPSec", nil, VPNKind.ikev2),
            ("VPN", "com.example.other", VPNKind.other),
          ] as [(String, String?, VPNKind)])
    func kindDetection(type: String, subtype: String?, expected: VPNKind) {
        #expect(VPNKind(interfaceType: type, subtype: subtype) == expected)
    }
}
