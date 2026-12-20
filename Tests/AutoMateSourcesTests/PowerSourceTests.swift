import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("PowerStateMapper")
struct PowerStateMapperTests {
    @Test("bateria: source, on_battery, charging, poziom i tryb oszczędzania")
    func onBattery() {
        let s = PowerStateMapper.state(from: PowerSnapshot(source: .battery, isCharging: false, batteryLevel: 42, lowPowerMode: true))
        #expect(s["power.source"] == "battery")
        #expect(s["power.on_battery"] == true)
        #expect(s["power.charging"] == false)
        #expect(s["power.battery_level"] == 42)
        #expect(s["power.low_power_mode"] == true)
    }

    @Test("zasilacz podczas ładowania")
    func acCharging() {
        let s = PowerStateMapper.state(from: PowerSnapshot(source: .ac, isCharging: true, batteryLevel: 80, lowPowerMode: false))
        #expect(s["power.source"] == "ac")
        #expect(s["power.on_battery"] == false)
        #expect(s["power.charging"] == true)
    }

    @Test("komputer bez baterii nie publikuje battery_level")
    func desktopHasNoLevel() {
        let s = PowerStateMapper.state(from: PowerSnapshot(source: .ac, isCharging: false, batteryLevel: nil, lowPowerMode: false))
        #expect(s["power.battery_level"] == nil)
        #expect(PowerStateMapper.allKeys.contains("power.battery_level"))
    }

    @Test("UPS to osobne źródło, nie bateria komputera")
    func ups() {
        let s = PowerStateMapper.state(from: PowerSnapshot(source: .ups, isCharging: false, batteryLevel: 90, lowPowerMode: false))
        #expect(s["power.source"] == "ups")
        #expect(s["power.on_battery"] == false)
    }
}

@Suite("PowerSource")
struct PowerSourceTests {
    private let onBattery = PowerSnapshot(source: .battery, isCharging: false, batteryLevel: 55, lowPowerMode: false)

    @Test("snapshot() mapuje stan dostawcy")
    func snapshot() async {
        let source = PowerSource(provider: FakePowerProvider(onBattery))
        #expect(await source.snapshot()["power.on_battery"] == true)
    }

    @Test("zmiana usuwa battery_level, gdy baterii już nie ma")
    func removesLevelWhenGone() async throws {
        let provider = FakePowerProvider(onBattery)
        let source = PowerSource(provider: provider, debounce: .zero)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setSnapshot(PowerSnapshot(source: .ac, isCharging: false, batteryLevel: nil, lowPowerMode: false))
        provider.trigger()

        let update = await updates.next()
        #expect(update?.values["power.source"] == "ac")
        #expect(update?.removed == ["power.battery_level"])
    }

    @Test("stop() zatrzymuje dostawcę, a błąd startu jest propagowany")
    func lifecycle() async throws {
        let provider = FakePowerProvider()
        let source = PowerSource(provider: provider)
        try await source.start(emit: { _ in })
        await source.stop()
        #expect(provider.stopCount == 1)

        provider.startError = .unavailable("IOKit")
        await #expect(throws: SourceError.self) { try await PowerSource(provider: provider).start(emit: { _ in }) }
    }
}
