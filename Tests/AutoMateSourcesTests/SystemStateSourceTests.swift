import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakeProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [StateKey: StateValue]
    private var handler: (@Sendable () -> Void)?
    var startError: (any Error)?
    private(set) var stopped = 0
    init(_ state: [StateKey: StateValue]) { current = state }
    func state() -> [StateKey: StateValue] { lock.withLock { current } }
    func start(onChange: @escaping @Sendable () -> Void) throws {
        if let startError { throw startError }
        lock.withLock { handler = onChange }
    }
    func stop() { lock.withLock { handler = nil; stopped += 1 } }
    func change(_ state: [StateKey: StateValue]) {
        let h = lock.withLock { current = state; return handler }
        h?()
    }
}

@Suite struct SystemStateSourceTests {
    private func make(_ provider: FakeProvider) -> SystemStateSource {
        SystemStateSource(id: "lid", keys: ["lid.closed"], debounce: .zero, provider: provider)
    }

    @Test func providesKeysUnderOwnPrefix() {
        #expect(make(FakeProvider([:])).provides == ["lid.*"])
    }

    @Test func emitsStateAndRemovesMissingKeys() async throws {
        let provider = FakeProvider(["lid.closed": .bool(false)])
        let source = make(provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()

        provider.change(["lid.closed": .bool(true)])
        #expect(await iterator.next()?.values["lid.closed"] == .bool(true))

        provider.change([:])
        #expect(await iterator.next()?.removed.contains("lid.closed") == true)
    }

    @Test func startFailurePropagatesAndStopIsIdempotent() async {
        let provider = FakeProvider([:])
        provider.startError = SourceError.unavailable("brak klapy")
        let source = make(provider)
        await #expect(throws: SourceError.unavailable("brak klapy")) { try await source.start { _ in } }
        await source.stop()
        await source.stop()
        #expect(provider.stopped == 2)
    }

    @Test func allSystemKeysAreDeclared() {
        #expect(SystemStateKeys.sleepCount == "sleep.sleep_count")
        #expect(SystemStateKeys.all.contains("session.logout_count"))
        #expect(SystemStateKeys.all.contains("monitor.connected"))
    }
}

@Suite struct SessionLoginTests {
    private let t = Date(timeIntervalSince1970: 1_000_000)

    @Test func freshUnhandledLoginFires() {
        #expect(SessionLogin.shouldFire(login: t, handled: nil, now: t.addingTimeInterval(30)))
    }

    @Test func alreadyHandledDoesNotFire() {
        #expect(!SessionLogin.shouldFire(login: t, handled: t, now: t.addingTimeInterval(30)))
    }

    @Test func oldLoginDoesNotFire() {
        #expect(!SessionLogin.shouldFire(login: t, handled: nil, now: t.addingTimeInterval(301)))
    }

    @Test func newerLoginThanHandledFires() {
        #expect(SessionLogin.shouldFire(login: t, handled: t.addingTimeInterval(-86_400), now: t.addingTimeInterval(1)))
    }

    @Test func unknownLoginDoesNotFire() {
        #expect(!SessionLogin.shouldFire(login: nil, handled: nil, now: t))
    }
}

@Suite struct MonitorElementTests {
    @Test func elementJoinsIdAndName() {
        #expect(MonitorElement.encode(uuid: "ABC", name: "LG") == "ABC\tLG")
    }

    @Test func tabInNameDoesNotBreakSplit() {
        #expect(MonitorElement.encode(uuid: "ABC", name: "L\tG") == "ABC\tL G")
    }
}

@Suite struct SystemStateRetryTests {
    private final class RetryingProvider: SystemStateProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable () -> Void)?
        func state() -> [StateKey: StateValue] { [:] }
        func start(onChange: @escaping @Sendable () -> Void) throws {}
        func stop() {}
        func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { self.handler = handler } }
        func askForRetry() { lock.withLock { handler }?() }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test func sourceForwardsRetryHandlerToProvider() {
        let provider = RetryingProvider()
        let source = SystemStateSource(id: "wifi", keys: ["wifi.ssid"], debounce: .zero, provider: provider)
        let counter = Counter()
        source.setRetryHandler { counter.add() }
        provider.askForRetry()
        #expect(counter.count == 1)
    }

    @Test func newSystemKeysAreDeclared() {
        for key: StateKey in ["wifi.ssid", "lan.connected", "focus.active", "usb.devices", "volume.mounted", "camera.running",
                              "audio.playing", "audio.recording"] {
            #expect(SystemStateKeys.all.contains(key), "\(key)")
        }
    }

    @Test func permissionHasFocusCase() {
        #expect(Permission.focus.rawValue == "focus")
    }
}
