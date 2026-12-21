import AutoMateCore
import Foundation
import Testing
@testable import AutoMateSources

private final class FakePublisher: IntermezzoPublishing, @unchecked Sendable {
    private let lock = NSLock()
    var data: Data?
    var running = true
    var onState: (@Sendable (Data?) -> Void)?
    var onEvent: (@Sendable (String) -> Void)?
    var onRunning: (@Sendable () -> Void)?
    var stopped = false
    /// Stan wysłany przez Intermezzo dokładnie w chwili instalowania obserwatorów (wyścig startu).
    var stateDuringObserve: Data?
    func readState() -> Data? { lock.withLock { data } }
    var isRunning: Bool { lock.withLock { running } }
    func observe(onState: @escaping @Sendable (Data?) -> Void, onEvent: @escaping @Sendable (String) -> Void, onRunningChanged: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        lock.withLock { self.onState = onState; self.onEvent = onEvent; self.onRunning = onRunningChanged }
        if let early = stateDuringObserve { onState(early) }
        return { [self] in lock.withLock { stopped = true } }
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var updates: [[StateKey: StateValue]] = []
    func add(_ update: StateUpdate) { lock.withLock { updates.append(update.values) } }
    var last: [StateKey: StateValue]? { lock.withLock { updates.last } }
    var count: Int { lock.withLock { updates.count } }
}

private func json(timer: String = "running", meeting: Bool = false, vpn: Bool = false, keepAwake: Bool = false) -> Data {
    Data("""
    {"timer":"\(timer)","inMeeting":\(meeting),"vpnConnected":\(vpn),"keepAwake":\(keepAwake),"focusActive":true,"focusModes":["Praca"],
     "pauseReasons":["outsideWorkZone"],"lightKelvin":3760,"nextBreakKind":"short"}
    """.utf8)
}

@Suite struct IntermezzoPublishedSourceTests {
    @Test func parsesTheStateFileAndTolerantlyIgnoresMissingFields() throws {
        let s = try #require(IntermezzoPublishedState(json: json(meeting: true)))
        #expect(s.timer == "running" && s.inMeeting && s.focusActive && s.focusModes == ["Praca"] && s.lightKelvin == 3760)
        #expect(IntermezzoPublishedState(json: Data("{}".utf8)) != nil)
        #expect(IntermezzoPublishedState(json: Data("{nie json".utf8)) == nil)                 // plik w połowie zapisu
    }

    @Test func startPublishesTheWholeSetAndNotificationsUpdateIt() async throws {
        let fake = FakePublisher(); fake.data = json()
        let source = IntermezzoPublishedSource(publisher: fake)
        let out = Collector()
        try await source.start(emit: { out.add($0) })
        let first = await source.snapshot()
        #expect(first[IntermezzoKeys.meeting] == .bool(false) && first[IntermezzoKeys.timer] == .string("running") && first[IntermezzoKeys.running] == .bool(true))
        fake.onState?(json(meeting: true))
        #expect(out.last?[IntermezzoKeys.meeting] == .bool(true))
        fake.onState?(Data("{pół".utf8))                                                         // zepsuty JSON z powiadomienia: bez zmiany stanu
        #expect(await source.snapshot()[IntermezzoKeys.meeting] == .bool(true))
        await source.stop()
        #expect(fake.stopped)
    }

    @Test func breakEventsBumpCountersOtherEventsAreIgnored() async throws {
        let fake = FakePublisher(); fake.data = json()
        let source = IntermezzoPublishedSource(publisher: fake)
        let out = Collector()
        try await source.start(emit: { out.add($0) })
        fake.onEvent?("breakSkipped"); fake.onEvent?("breakSkipped"); fake.onEvent?("breakCompleted")
        let before = out.count
        fake.onEvent?("meetingBegan")                                                            // wynika ze stanu, nie z licznika
        #expect(out.count == before)
        let snap = await source.snapshot()
        #expect(snap[IntermezzoKeys.breaksSkipped] == .int(2) && snap[IntermezzoKeys.breaksCompleted] == .int(1) && snap[IntermezzoKeys.breaksPostponed] == .int(0))
    }

    // Przerwa podtrzymuje wybudzenie, ale to nie jest „włączenie czuwania” przez użytkownika (jak w `IntermezzoSource.tick`).
    @Test func aBreakDoesNotCountAsTurningKeepAwakeOnOrOff() async throws {
        let fake = FakePublisher(); fake.data = json()
        let source = IntermezzoPublishedSource(publisher: fake)
        let out = Collector()
        try await source.start(emit: { out.add($0) })
        fake.onState?(json(timer: "onBreak", keepAwake: true))
        #expect(out.last?[IntermezzoSource.breakKey] == .bool(true) && out.last?[IntermezzoSource.awakeKey] == .bool(false))
        fake.onState?(json(keepAwake: false))
        #expect(out.last?[IntermezzoSource.awakeKey] == .bool(false))
        fake.onState?(json(keepAwake: true))                                                     // użytkownik włącza czuwanie
        fake.onState?(json(timer: "onBreak", keepAwake: false))
        #expect(out.last?[IntermezzoSource.awakeKey] == .bool(true))                             // przerwa go nie wyłącza
    }

    @Test func aStateSentWhileObserversAreInstalledIsNotLost() async throws {
        let fake = FakePublisher(); fake.data = json(); fake.stateDuringObserve = json(meeting: true)
        let source = IntermezzoPublishedSource(publisher: fake)
        try await source.start(emit: { _ in })
        #expect(await source.snapshot()[IntermezzoKeys.meeting] == .bool(true))
    }

    @Test func theRunningGateReportsOnlyRealTransitions() {
        let gate = RunningGate(initial: true)
        #expect(gate.update(true) == false && gate.update(false) == true && gate.update(false) == false && gate.update(true) == true)
    }

    @Test func aStoppedIntermezzoMeansEverythingOffDespiteAStaleFile() async throws {
        let fake = FakePublisher(); fake.data = json(meeting: true, vpn: true, keepAwake: true)
        let source = IntermezzoPublishedSource(publisher: fake)
        let out = Collector()
        try await source.start(emit: { out.add($0) })
        #expect(await source.snapshot()[IntermezzoSource.awakeKey] == .bool(true))
        fake.running = false
        fake.onRunning?()
        let snap = out.last
        #expect(snap?[IntermezzoKeys.running] == .bool(false) && snap?[IntermezzoKeys.meeting] == .bool(false) && snap?[IntermezzoSource.awakeKey] == .bool(false))
    }

    @Test func withoutTheFileTheSourceIsUnavailableAndTheAdaptiveOneFallsBackToTheLegacyProbe() async throws {
        let fake = FakePublisher()                                                               // brak pliku
        await #expect(throws: SourceError.self) { try await IntermezzoPublishedSource(publisher: fake).start(emit: { _ in }) }
        struct Probe: IntermezzoProbing { func probe() -> IntermezzoState { IntermezzoState(running: true, breakVisible: false, awake: true) } }
        let adaptive = IntermezzoAdaptiveSource(publisher: fake, legacy: IntermezzoSource(probe: Probe()))
        try await adaptive.start(emit: { _ in })
        #expect(await adaptive.snapshot()[IntermezzoSource.awakeKey] == .bool(true))             // stary odczyt działa
        await adaptive.stop()
        fake.data = json(keepAwake: false)
        try await adaptive.start(emit: { _ in })
        #expect(await adaptive.snapshot()[IntermezzoKeys.timer] == .string("running"))           // opublikowany stan
        await adaptive.stop()
    }
}

@Suite struct IntermezzoDocumentedFieldsTests {
    @Test func optionalFieldsParseAndNullsStayAbsent() throws {
        let json = Data("""
        {"timer":"onBreak","nextBreakAt":"2026-11-08T09:41:00Z","breakKind":"long","breakEndsAt":"2026-11-08T09:51:00Z","inWorkingHours":null,
         "inWorkZone":true,"workZoneSources":["vpn","lan"],"pauseReasons":["manual"]}
        """.utf8)
        let s = try #require(IntermezzoPublishedState(json: json))
        #expect(s.onBreak && s.breakKind == "long" && s.nextBreakAt != nil && s.breakEndsAt != nil && s.inWorkingHours == nil && s.workZoneSources == ["vpn", "lan"])
        let values = IntermezzoPublishedSource.values(s, running: true, counters: [:])
        #expect(values[IntermezzoKeys.nextBreakAt] != nil && values[IntermezzoKeys.inWorkingHours] == nil && values[IntermezzoSource.breakKey] == .bool(true))
        #expect(IntermezzoPublishedState(json: Data(#"{"timer":"paused"}"#.utf8))?.onBreak == false)
        #expect(IntermezzoPublishedState(json: Data(#"{"timer":"running"}"#.utf8))?.onBreak == false)
    }
}
