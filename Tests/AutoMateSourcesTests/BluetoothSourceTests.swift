import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("BluetoothSource")
struct BluetoothSourceTests {
    private let mouse = BluetoothDevice(name: "MX Master 4 M", address: "d5-17-e2-9d-42-b9")
    private let phone = BluetoothDevice(name: "J23i", address: "28-49-e9-37-f9-74")

    @Test("mapper: nazwy, adresy i liczba połączonych urządzeń")
    func mapper() {
        let s = BluetoothStateMapper.state(from: BluetoothSnapshot(connected: [mouse, phone]))
        #expect(s["bluetooth.connected"] == .set(["MX Master 4 M", "J23i"]))
        #expect(s["bluetooth.addresses"] == .set(["d5-17-e2-9d-42-b9", "28-49-e9-37-f9-74"]))
        #expect(s["bluetooth.count"] == 2)
    }

    @Test("brak urządzeń: puste zbiory i zero")
    func empty() {
        let s = BluetoothStateMapper.state(from: BluetoothSnapshot(connected: []))
        #expect(s["bluetooth.connected"] == .set([]))
        #expect(s["bluetooth.count"] == 0)
    }

    @Test("dwa urządzenia o tej samej nazwie zostają rozróżnione adresem")
    func duplicateNames() {
        let a = BluetoothDevice(name: "Mysz BT 3", address: "aa"), b = BluetoothDevice(name: "Mysz BT 3", address: "bb")
        let s = BluetoothStateMapper.state(from: BluetoothSnapshot(connected: [a, b]))
        #expect(s["bluetooth.connected"] == .set(["Mysz BT 3"]))
        #expect(s["bluetooth.addresses"] == .set(["aa", "bb"]))
        #expect(s["bluetooth.count"] == 2)
    }

    @Test("urządzenie bez nazwy dostaje adres jako nazwę")
    func unnamed() {
        let s = BluetoothStateMapper.state(from: BluetoothSnapshot(connected: [BluetoothDevice(name: nil, address: "cc")]))
        #expect(s["bluetooth.connected"] == .set(["cc"]))
    }

    @Test("callback dostawcy emituje pełny update z nowym stanem")
    func callbackEmits() async throws {
        let provider = FakeBluetoothProvider(BluetoothSnapshot(connected: [mouse]))
        let source = BluetoothSource(provider: provider, debounce: .zero)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setSnapshot(BluetoothSnapshot(connected: []))
        provider.trigger()

        let update = await updates.next()
        #expect(update?.values["bluetooth.count"] == 0)
        #expect(update?.removed.isEmpty == true)
    }

    @Test("snapshot(), stop() i błąd startu")
    func lifecycle() async throws {
        let provider = FakeBluetoothProvider(BluetoothSnapshot(connected: [mouse]))
        let source = BluetoothSource(provider: provider)
        #expect(await source.snapshot()["bluetooth.count"] == 1)
        try await source.start(emit: { _ in })
        await source.stop()
        #expect(provider.stopCount == 1)

        provider.startError = .unavailable("IOBluetooth")
        await #expect(throws: SourceError.self) { try await BluetoothSource(provider: provider).start(emit: { _ in }) }
    }
}
