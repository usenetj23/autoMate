import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("VPNSource")
struct VPNSourceTests {
    private let connected = VPNSnapshot(
        services: [.make("VPN firmowy", interface: "ppp0")], primaryInterface: "en8")

    @Test("snapshot() mapuje bieżący stan dostawcy na klucze vpn.*")
    func snapshotMapsProviderState() async {
        let source = VPNSource(provider: FakeVPNProvider(connected))

        let state = await source.snapshot()

        #expect(state["vpn.connected"] == true)
        #expect(state["vpn.active"] == .set(["VPN firmowy"]))
    }

    @Test("callback dostawcy emituje pełny update bez usuwania kluczy")
    func callbackEmitsUpdate() async throws {
        let provider = FakeVPNProvider(connected)
        let source = VPNSource(provider: provider, debounce: .zero)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setSnapshot(VPNSnapshot(services: [.make("VPN firmowy", state: .disconnected)], primaryInterface: "en8"))
        provider.trigger()

        let update = await updates.next()
        #expect(update?.values["vpn.connected"] == false)
        #expect(update?.values["vpn.interfaces"] == .set([]))
        #expect(update?.removed.isEmpty == true)
    }

    @Test("stop() zatrzymuje dostawcę")
    func stopStopsProvider() async throws {
        let provider = FakeVPNProvider()
        let source = VPNSource(provider: provider)
        try await source.start(emit: { _ in })

        await source.stop()

        #expect(provider.stopCount == 1)
    }

    @Test("błąd startu dostawcy jest propagowany jako SourceError")
    func startFailurePropagates() async {
        let provider = FakeVPNProvider()
        provider.startError = .unavailable("SCPreferences")
        let source = VPNSource(provider: provider)

        await #expect(throws: SourceError.unavailable("SCPreferences")) {
            try await source.start(emit: { _ in })
        }
    }

    @Test("źródło deklaruje wzorzec vpn.* i domyślny debounce")
    func declaration() {
        let source = VPNSource(provider: FakeVPNProvider())
        #expect(source.provides == ["vpn.*"])
        #expect(source.requires.isEmpty)
        #expect(source.debounce == .milliseconds(750))
    }

    @Test("integracja z rejestrem: zmiana połączenia trafia do StateStore")
    func registryIntegration() async {
        let provider = FakeVPNProvider()
        let store = StateStore()
        let registry = SourceRegistry(store: store)
        await registry.register(VPNSource(provider: provider, debounce: .zero))
        await registry.retain(["vpn.connected"])
        #expect(await store.get("vpn.connected") == false)
        var changes = await store.changes().makeAsyncIterator()

        provider.setSnapshot(connected)
        provider.trigger()

        while let change = await changes.next() {
            if change.key == "vpn.connected" {
                #expect(change.new == true)
                break
            }
        }
        #expect(await store.get("vpn.active") == .set(["VPN firmowy"]))
    }
}
