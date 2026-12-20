import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("WindowSource")
struct WindowSourceTests {
    @Test("mapper: tytuł okna na wierzchu, a bez okna klucz nie istnieje")
    func mapper() {
        #expect(WindowStateMapper.state(from: WindowSnapshot(title: "Raport.xlsx"))["window.title"] == "Raport.xlsx")
        #expect(WindowStateMapper.state(from: WindowSnapshot(title: nil))["window.title"] == nil)
        #expect(WindowStateMapper.allKeys == ["window.title"])
    }

    @Test("brak zgody Accessibility to SourceError.denied(.accessibility), bez startu dostawcy")
    func deniedWithoutAccessibility() async {
        let provider = FakeWindowProvider()
        provider.deny()
        let source = WindowSource(provider: provider)
        #expect(source.requires == [.accessibility])

        await #expect(throws: SourceError.denied(.accessibility)) { try await source.start(emit: { _ in }) }
    }

    @Test("zmiana okna emituje tytuł, a zniknięcie okna usuwa klucz")
    func changesAndRemoval() async throws {
        let provider = FakeWindowProvider(WindowSnapshot(title: "A"))
        let source = WindowSource(provider: provider, debounce: .zero)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setSnapshot(WindowSnapshot(title: "B"))
        provider.trigger()
        #expect(await updates.next()?.values["window.title"] == "B")

        provider.setSnapshot(WindowSnapshot(title: nil))
        provider.trigger()
        #expect(await updates.next()?.removed == ["window.title"])
    }

    @Test("snapshot() i stop()")
    func lifecycle() async throws {
        let provider = FakeWindowProvider(WindowSnapshot(title: "X"))
        let source = WindowSource(provider: provider)
        #expect(await source.snapshot()["window.title"] == "X")
        try await source.start(emit: { _ in })
        await source.stop()
        #expect(provider.stopCount == 1)
    }
}
