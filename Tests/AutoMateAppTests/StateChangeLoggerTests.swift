import AutoMateCore
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateApp

/// Zapisy logu i liczba subskrypcji; `waitFor` czeka bez sleepów.
private final class LogSink: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private var subscribed = 0
    private let ticks: AsyncStream<Void>
    private let tick: AsyncStream<Void>.Continuation
    init() { (ticks, tick) = AsyncStream<Void>.makeStream() }

    var lines: [String] { lock.withLock { items } }
    var subscriptions: Int { lock.withLock { subscribed } }
    func add(_ line: String) {
        lock.withLock { items.append(line) }
        tick.yield()
    }
    func noteSubscription() { lock.withLock { subscribed += 1 } }
    func waitFor(_ predicate: @Sendable ([String]) -> Bool) async {
        var iterator = ticks.makeAsyncIterator()
        while !predicate(lines) { guard await iterator.next() != nil else { return } }
    }
}

@Suite struct StateChangeLoggerTests {
    private let sink = LogSink()
    private let source = StubSource(id: "vpn", provides: ["vpn.*"], snapshot: ["vpn.connected": .bool(false)])

    private func makeLogger(enabled: Bool) -> StateChangeLogger {
        let sink = self.sink
        return StateChangeLogger(
            enabled: enabled, write: { sink.add($0) },
            subscribe: { daemon in
                sink.noteSubscription()
                return await daemon.changes()
            })
    }

    private func makeDaemon() throws -> Daemon {
        let yaml = "rules:\n  - { name: r, when: { key: vpn.connected, is: true }, on_enter: [ { shortcut: X } ] }"
        return Daemon(configuration: try Configuration.parse(yaml: yaml), sources: [source], runner: ActionLog())
    }

    @Test("wyłączony log nie subskrybuje demona")
    func disabledDoesNotSubscribe() async throws {
        let logger = makeLogger(enabled: false)
        let daemon = try makeDaemon()
        await logger.attach(daemon)
        await daemon.start()
        source.send(.set("vpn.connected", true))
        await daemon.stop()
        #expect(sink.subscriptions == 0)
        #expect(sink.lines.isEmpty)
    }

    @Test("włączony log zapisuje zmiany, a konsument kończy się przy zatrzymaniu demona, także z końcowym idle")
    func consumerEndsOnStop() async throws {
        let logger = makeLogger(enabled: true)
        let daemon = try makeDaemon()
        await logger.attach(daemon)
        await daemon.start()
        await daemon.stop()
        await logger.waitForConsumerEnd()
        #expect(sink.subscriptions == 1)
        #expect(sink.lines.contains { $0.contains("source.vpn.status") && $0.contains("idle") })
    }

    @Test("włączenie w trakcie pracy subskrybuje bieżącego demona, a wyłączenie kończy konsumenta")
    func toggleAtRuntime() async throws {
        let logger = makeLogger(enabled: false)
        let daemon = try makeDaemon()
        await logger.attach(daemon)
        await daemon.start()

        await logger.setEnabled(true)
        #expect(sink.subscriptions == 1)
        source.send(.set("vpn.connected", true))
        await sink.waitFor { $0.contains { $0.contains("vpn.connected") } }

        await logger.setEnabled(false)
        await logger.waitForConsumerEnd()
        let count = sink.lines.count
        source.send(.set("vpn.connected", false))
        await daemon.stop()
        #expect(sink.lines.count == count)
    }

    @Test("wymiana demona kończy konsumenta poprzedniego")
    func swapReplacesConsumer() async throws {
        let logger = makeLogger(enabled: true)
        let first = try makeDaemon()
        await logger.attach(first)
        await first.start()
        await first.stop()
        let second = try makeDaemon()
        await logger.attach(second)
        #expect(sink.subscriptions == 2)
        await second.start()
        await second.stop()
        await logger.waitForConsumerEnd()
    }

    @Test("po zakończeniu demona włączenie logu niczego nie subskrybuje")
    func enableAfterConsumedDaemonEnded() async throws {
        let logger = makeLogger(enabled: true)
        let daemon = try makeDaemon()
        await logger.attach(daemon)
        await daemon.start()
        await daemon.stop()
        await logger.waitForConsumerEnd()
        await logger.setEnabled(false)
        await logger.setEnabled(true)
        #expect(sink.subscriptions == 1)
    }
}

@Suite struct StateChangeRedactionTests {
    @Test func messageContentNeverReachesTheDiagnosticLog() {
        let change = StateChange(key: "messages.last", old: nil, new: .string("+48500100200\tTajna treść"), at: Date(), sourceID: "messages")
        let line = StateChangeLogger.describe(change)
        #expect(!line.contains("Tajna") && !line.contains("+48500100200"))
        #expect(line.contains("messages.last"))
        let count = StateChangeLogger.describe(StateChange(key: "messages.count", old: .int(1), new: .int(2), at: Date(), sourceID: "messages"))
        #expect(count.contains("messages.count") && count.contains("2"))
        let other = StateChangeLogger.describe(StateChange(key: "vpn.connected", old: nil, new: .bool(true), at: Date(), sourceID: "vpn"))
        #expect(other.contains("vpn.connected") && other.contains("true"))
    }
}
