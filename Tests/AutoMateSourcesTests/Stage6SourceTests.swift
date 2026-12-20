import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakePlaces: PlaceMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String, Bool) -> Void)?
    private(set) var started: [String: PlaceRegion] = [:]
    private(set) var stopCount = 0
    var failure: SourceError?

    func start(_ regions: [String: PlaceRegion], onState: @escaping @Sendable (String, Bool) -> Void) throws {
        if let failure { throw failure }
        lock.withLock { handler = onState; started = regions }
    }
    func stop() { lock.withLock { stopCount += 1; handler = nil } }
    func report(_ name: String, _ inside: Bool) { lock.withLock { handler }?(name, inside) }
    var isStarted: Bool { lock.withLock { handler != nil } }
}

@Suite struct PlaceSourceTests {
    private let office = PlaceRegion(latitude: 52.2297, longitude: 21.0122, radius: 200)

    @Test func publishesInsideOnlyAfterTheStateIsKnownAndOnlyOnChange() async throws {
        let provider = FakePlaces()
        let source = PlaceSource(regions: ["t-a": office], provider: provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        #expect(await source.snapshot().isEmpty)                 // stan nieznany: brak klucza, więc start niczego nie odpali
        var iterator = stream.makeAsyncIterator()

        provider.report("t-a", false)
        #expect(await iterator.next()?.values[PlaceSource.key("t-a")] == .bool(false))
        provider.report("t-a", false)                            // powtórka bez zmiany nic nie emituje
        provider.report("t-a", true)
        #expect(await iterator.next()?.values[PlaceSource.key("t-a")] == .bool(true))
        #expect(await source.snapshot()[PlaceSource.key("t-a")] == .bool(true))
    }

    @Test func emptyListDoesNothingAndStopStopsTheProvider() async throws {
        let provider = FakePlaces()
        try await PlaceSource(regions: [:], provider: provider).start { _ in }
        #expect(!provider.isStarted)

        let source = PlaceSource(regions: ["t-a": office], provider: provider)
        try await source.start { _ in }
        #expect(provider.isStarted)
        #expect(provider.started["t-a"] == office)
        await source.stop()
        #expect(!provider.isStarted)
    }

    @Test func gateFailureSurfacesAndDoesNotStartTheProvider() async {
        let provider = FakePlaces()
        let source = PlaceSource(regions: ["t-a": office], provider: provider, gate: { _ in throw SourceError.denied(.location) })
        await #expect(throws: SourceError.denied(.location)) { try await source.start { _ in } }
        #expect(!provider.isStarted)
    }

    @Test func gateReceivesTheRetryHandlerFromTheRegistry() async throws {
        let provider = FakePlaces()
        let called = Locked(false)
        let source = PlaceSource(regions: ["t-a": office], provider: provider, gate: { retry in retry() })
        source.setRetryHandler { called.set(true) }
        try await source.start { _ in }
        #expect(called.value)
    }

    @Test func restartForgetsThePreviousState() async throws {
        let provider = FakePlaces()
        let source = PlaceSource(regions: ["t-a": office], provider: provider)
        try await source.start { _ in }
        provider.report("t-a", true)
        await source.stop()
        try await source.start { _ in }
        #expect(await source.snapshot().isEmpty)
    }

    @Test func regionProblems() {
        #expect(office.problem == nil)
        #expect(PlaceRegion(latitude: 0, longitude: 0, radius: 200).problem != nil)       // środek nieustawiony
        #expect(PlaceRegion(latitude: 91, longitude: 10, radius: 200).problem != nil)
        #expect(PlaceRegion(latitude: 10, longitude: 181, radius: 200).problem != nil)
        #expect(PlaceRegion(latitude: 10, longitude: 10, radius: 99).problem != nil)
        #expect(PlaceRegion(latitude: 10, longitude: 10, radius: 100_001).problem != nil)
        #expect(PlaceRegion(latitude: .nan, longitude: 10, radius: 200).problem != nil)
    }
}

@Suite struct ResourceProviderTests {
    @Test func stateHasBothKeysWithSaneValues() {
        let state = SystemResourceProvider().state()
        if case .int(let memory)? = state[SystemResourceProvider.memoryKey] { #expect((0...100).contains(memory)) }
        if case .int(let disk)? = state[SystemResourceProvider.diskKey] { #expect(disk >= 0) }
        #expect(state.keys.allSatisfy { [SystemResourceProvider.memoryKey, SystemResourceProvider.diskKey].contains($0) })
        #expect(!state.isEmpty)
    }

    @Test func startArmsATimerAndStopCancelsIt() throws {
        let fired = Locked(0)
        let provider = SystemResourceProvider(interval: 0.05)
        try provider.start { fired.update { $0 += 1 } }
        Thread.sleep(forTimeInterval: 0.3)
        provider.stop()
        let after = fired.value
        #expect(after >= 1)
        Thread.sleep(forTimeInterval: 0.2)
        #expect(fired.value == after)                            // po stop() timer nie odpala
        provider.stop()                                          // idempotentne
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func set(_ new: T) { lock.withLock { stored = new } }
    func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
}

private final class FakeWatcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([FolderKeys.Change]) -> Void] = [:]
    private(set) var cancelled = 0
    var failure: SourceError?

    private struct Watch: FolderWatch {
        let onCancel: @Sendable () -> Void
        func cancel() { onCancel() }
    }

    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        if let failure { throw failure }
        lock.withLock { handlers[path] = onChanges }
        return Watch { [weak self] in self?.lock.withLock { self?.cancelled += 1 } }
    }
    func touch(_ path: String) { lock.withLock { handlers[path] }?([.init(path: path, kind: .modified)]) }
    var watched: Set<String> { lock.withLock { Set(handlers.keys) } }
}

private final class FakeFiles: FileReading, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String: String] = [:]
    func set(_ path: String, _ text: String?) { lock.withLock { texts[path] = text } }
    func readText(atPath path: String) -> String? { lock.withLock { texts[path] } }
}

@Suite struct FileContentSourceTests {
    private let path = "/tmp/app.log"
    private func rule() -> FileContentRule { FileContentRule(path: path, matches: { $0.localizedCaseInsensitiveContains("error") }) }

    @Test func startPublishesTheCurrentMatchInTheSnapshot() async throws {
        let files = FakeFiles()
        files.set(path, "all fine\nERROR: disk")
        let source = FileContentSource(rules: ["t-a": rule()], watcher: FakeWatcher(), reader: files)
        try await source.start { _ in }
        #expect(await source.snapshot()[FileContentSource.key("t-a")] == .bool(true))
    }

    @Test func emitsOnlyWhenTheMatchFlips() async throws {
        let files = FakeFiles()
        files.set(path, "ok")
        let watcher = FakeWatcher()
        let source = FileContentSource(rules: ["t-a": rule()], watcher: watcher, reader: files)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()
        #expect(await source.snapshot()[FileContentSource.key("t-a")] == .bool(false))

        watcher.touch(path)                                       // treść bez zmiany wyniku: nic
        files.set(path, "now an Error here")
        watcher.touch(path)
        #expect(await iterator.next()?.values[FileContentSource.key("t-a")] == .bool(true))
        files.set(path, nil)                                      // plik zniknął = nie pasuje
        watcher.touch(path)
        #expect(await iterator.next()?.values[FileContentSource.key("t-a")] == .bool(false))
    }

    @Test func missingFileAtStartDoesNotMatchAndWatchFailureIsReportedAndCleansUp() async {
        let source = FileContentSource(rules: ["t-a": rule()], watcher: FakeWatcher(), reader: FakeFiles())
        try? await source.start { _ in }
        #expect(await source.snapshot()[FileContentSource.key("t-a")] == .bool(false))

        let watcher = FakeWatcher()
        watcher.failure = .unavailable("folder nie istnieje")
        let failing = FileContentSource(rules: ["t-a": rule()], watcher: watcher, reader: FakeFiles())
        await #expect(throws: SourceError.unavailable("folder nie istnieje")) { try await failing.start { _ in } }
    }

    @Test func stopCancelsEveryWatchAndEmptyListWatchesNothing() async throws {
        let watcher = FakeWatcher()
        let other = FileContentRule(path: "/tmp/b.log", matches: { _ in true })
        let source = FileContentSource(rules: ["t-a": rule(), "t-b": other], watcher: watcher, reader: FakeFiles())
        try await source.start { _ in }
        #expect(watcher.watched == [path, "/tmp/b.log"])
        await source.stop()
        #expect(watcher.cancelled == 2)

        let idle = FakeWatcher()
        try await FileContentSource(rules: [:], watcher: idle, reader: FakeFiles()).start { _ in }
        #expect(idle.watched.isEmpty)
    }

    @Test func systemReaderReadsOnlyTheBeginningOfBigFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("big.txt")
        let head = String(repeating: "a", count: FileContentSource.maxBytes)
        try (head + "TAIL").write(to: file, atomically: true, encoding: .utf8)
        let text = SystemFileReader().readText(atPath: file.path)
        #expect(text?.utf8.count == FileContentSource.maxBytes)
        #expect(text?.contains("TAIL") == false)
        #expect(SystemFileReader().readText(atPath: dir.appendingPathComponent("brak").path) == nil)
    }
}

private final class FakeScanner: BLEScanning, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String?, Int) -> Void)?
    private(set) var retry: (@Sendable () -> Void)?
    private(set) var stopCount = 0
    var failure: SourceError?

    func start(onAdvertisement: @escaping @Sendable (String?, Int) -> Void, retry: @escaping @Sendable () -> Void) throws {
        if let failure { throw failure }
        lock.withLock { handler = onAdvertisement; self.retry = retry }
    }
    func stop() { lock.withLock { stopCount += 1; handler = nil } }
    func advertise(_ name: String?, rssi: Int) { lock.withLock { handler }?(name, rssi) }
    var isScanning: Bool { lock.withLock { handler != nil } }
}

private final class Moment: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

@Suite(.timeLimit(.minutes(1))) struct BLENearbySourceTests {
    private let match = BLENearbyMatch(namePart: "tag", minRSSI: -70, absentSeconds: 30)
    private let key = BLENearbySource.key("t-a")

    private func make(_ scanner: FakeScanner, _ moment: Moment, _ clock: ManualClock) -> BLENearbySource {
        BLENearbySource(matches: ["t-a": match], scanner: scanner, clock: clock, now: { moment.date })
    }

    @Test func keyDoesNotExistUntilTheStateIsKnownAndTheFirstSightingIsTheBaseline() async throws {
        let (scanner, moment, clock) = (FakeScanner(), Moment(), ManualClock())
        let source = make(scanner, moment, clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        #expect(await source.snapshot().isEmpty)                 // brak klucza = start źródła niczego nie odpali
        var iterator = stream.makeAsyncIterator()

        scanner.advertise("Other", rssi: -40)                    // zła nazwa
        scanner.advertise(nil, rssi: -40)                        // reklama bez nazwy
        scanner.advertise("My TAG 1", rssi: -80)                 // za słaby sygnał
        #expect(await source.snapshot().isEmpty)
        scanner.advertise("My TAG 1", rssi: -60)
        #expect(await iterator.next()?.values[key] == .bool(true))
        scanner.advertise("My TAG 1", rssi: -55)                 // kolejne reklamy nie emitują
        #expect(await source.snapshot()[key] == .bool(true))
    }

    @Test func noSightingDuringTheSettleWindowMeansAwayAndALaterSightingIsARealTransition() async throws {
        let (scanner, moment, clock) = (FakeScanner(), Moment(), ManualClock())
        let source = make(scanner, moment, clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()

        moment.advance(BLENearbySource.settleSeconds)
        clock.advance(by: .seconds(BLENearbySource.settleSeconds))
        #expect(await iterator.next()?.values[key] == .bool(false))
        scanner.advertise("tag", rssi: -50)
        #expect(await iterator.next()?.values[key] == .bool(true))
    }

    @Test func silenceLongerThanTheLimitMarksTheDeviceAway() async throws {
        let (scanner, moment, clock) = (FakeScanner(), Moment(), ManualClock())
        let source = make(scanner, moment, clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()

        scanner.advertise("tag", rssi: -50)
        #expect(await iterator.next()?.values[key] == .bool(true))
        moment.advance(20); clock.advance(by: .seconds(20))
        scanner.advertise("tag", rssi: -50)                      // odświeża termin: 30 s od teraz
        moment.advance(20); clock.advance(by: .seconds(20))      // 40 s od pierwszej reklamy, ale 20 od ostatniej
        #expect(await source.snapshot()[key] == .bool(true))
        moment.advance(10); clock.advance(by: .seconds(10))
        #expect(await iterator.next()?.values[key] == .bool(false))
    }

    @Test func noTimerWhenNothingIsNearbyAndStopStopsScanning() async throws {
        let (scanner, moment, clock) = (FakeScanner(), Moment(), ManualClock())
        let source = make(scanner, moment, clock)
        try await source.start { _ in }
        #expect(scanner.isScanning)
        await source.stop()
        #expect(!scanner.isScanning)
        scanner.advertise("tag", rssi: -40)                      // po stop nic nie dociera
        #expect(await source.snapshot().isEmpty)
    }

    @Test func scannerFailureSurfacesAndEmptyListNeverScans() async {
        let scanner = FakeScanner()
        scanner.failure = .denied(.bluetooth)
        let failing = make(scanner, Moment(), ManualClock())
        await #expect(throws: SourceError.denied(.bluetooth)) { try await failing.start { _ in } }

        let idle = FakeScanner()
        try? await BLENearbySource(matches: [:], scanner: idle).start { _ in }
        #expect(!idle.isScanning)
    }

    @Test func retryHandlerReachesTheScanner() async throws {
        let scanner = FakeScanner()
        let called = Locked(false)
        let source = make(scanner, Moment(), ManualClock())
        source.setRetryHandler { called.set(true) }
        try await source.start { _ in }
        scanner.retry?()
        #expect(called.value)
    }

    @Test func matchProblemsAndAcceptance() {
        #expect(match.problem == nil)
        #expect(BLENearbyMatch(namePart: " ").problem != nil)
        #expect(BLENearbyMatch(namePart: "x", minRSSI: -20).problem != nil)
        #expect(BLENearbyMatch(namePart: "x", minRSSI: -101).problem != nil)
        #expect(BLENearbyMatch(namePart: "x", absentSeconds: 5).problem != nil)
        #expect(BLENearbyMatch(namePart: "x", absentSeconds: 3601).problem != nil)
        #expect(match.accepts(name: "MY TAG", rssi: -70))
        #expect(!match.accepts(name: "MY TAG", rssi: -71))
        #expect(!match.accepts(name: nil, rssi: -10))
    }
}

private final class FakeIntermezzo: IntermezzoProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var current = IntermezzoState()
    func set(_ state: IntermezzoState) { lock.withLock { current = state } }
    func probe() -> IntermezzoState { lock.withLock { current } }
}

@Suite(.timeLimit(.minutes(1))) struct IntermezzoSourceTests {
    private let breakKey = IntermezzoSource.breakKey
    private let awakeKey = IntermezzoSource.awakeKey

    private func started(_ fake: FakeIntermezzo, clock: ManualClock) async throws -> (IntermezzoSource, AsyncStream<StateUpdate>) {
        let source = IntermezzoSource(probe: fake, clock: clock, interval: .seconds(2))
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        return (source, stream)
    }

    @Test func withoutIntermezzoBothKeysAreFalse() async throws {
        let (source, _) = try await started(FakeIntermezzo(), clock: ManualClock())
        let snapshot = await source.snapshot()
        #expect(snapshot[breakKey] == .bool(false) && snapshot[awakeKey] == .bool(false))
        await source.stop()
    }

    @Test func awakeIsPublishedOnTheFirstPollAndBreakNeedsTwo() async throws {
        let (fake, clock) = (FakeIntermezzo(), ManualClock())
        fake.set(IntermezzoState(running: true))
        let (source, stream) = try await started(fake, clock: clock)
        var iterator = stream.makeAsyncIterator()

        fake.set(IntermezzoState(running: true, breakVisible: false, awake: true))
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[awakeKey] == .bool(true))    // czuwanie bez przerwy: od razu

        fake.set(IntermezzoState(running: true, breakVisible: true, awake: true))
        clock.advance(by: .seconds(2))                            // jeden odczyt nakładki to jeszcze może być błysk
        #expect(await source.snapshot()[breakKey] == .bool(false))
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[breakKey] == .bool(true))

        fake.set(IntermezzoState(running: true, breakVisible: false, awake: true))
        clock.advance(by: .seconds(2))                            // koniec przerwy od razu
        #expect(await iterator.next()?.values[breakKey] == .bool(false))
        await source.stop()
    }

    @Test func aFlashThatDisappearsNeverBecomesABreak() async throws {
        let (fake, clock) = (FakeIntermezzo(), ManualClock())
        fake.set(IntermezzoState(running: true))
        let (source, _) = try await started(fake, clock: clock)
        fake.set(IntermezzoState(running: true, breakVisible: true))
        clock.advance(by: .seconds(2))
        fake.set(IntermezzoState(running: true, breakVisible: false))
        clock.advance(by: .seconds(2))
        fake.set(IntermezzoState(running: true, breakVisible: true))
        clock.advance(by: .seconds(2))                            // znów pierwszy odczyt z rzędu
        #expect(await source.snapshot()[breakKey] == .bool(false))
        await source.stop()
    }

    @Test func startingInTheMiddleOfABreakAcceptsItWithoutAnEvent() async throws {
        let fake = FakeIntermezzo()
        fake.set(IntermezzoState(running: true, breakVisible: true, awake: true))
        let (source, _) = try await started(fake, clock: ManualClock())
        let snapshot = await source.snapshot()
        #expect(snapshot[breakKey] == .bool(true))
        #expect(snapshot[awakeKey] == .bool(false))               // czuwanie wymuszone przez przerwę to nie czuwanie użytkownika
        await source.stop()
    }

    @Test func awakeForcedByABreakNeverFiresAndUserAwakeSurvivesIt() async throws {
        let (fake, clock) = (FakeIntermezzo(), ManualClock())
        fake.set(IntermezzoState(running: true, breakVisible: false, awake: false))
        let (source, stream) = try await started(fake, clock: clock)
        var iterator = stream.makeAsyncIterator()

        // Przerwa włącza czuwanie razem z nakładką: żadnego „awake”.
        fake.set(IntermezzoState(running: true, breakVisible: true, awake: true))
        clock.advance(by: .seconds(2))
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[breakKey] == .bool(true))
        #expect(await source.snapshot()[awakeKey] == .bool(false))
        // Po przerwie czuwanie znika razem z nakładką: nadal bez zdarzenia „awakeOff”.
        fake.set(IntermezzoState(running: true, breakVisible: false, awake: false))
        clock.advance(by: .seconds(2))
        let end = await iterator.next()
        #expect(end?.values[breakKey] == .bool(false) && end?.values[awakeKey] == .bool(false))

        // Czuwanie włączone przez użytkownika przetrwa przerwę (przerwa je tylko podtrzymuje).
        fake.set(IntermezzoState(running: true, breakVisible: false, awake: true))
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[awakeKey] == .bool(true))
        fake.set(IntermezzoState(running: true, breakVisible: true, awake: true))
        clock.advance(by: .seconds(2))
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[breakKey] == .bool(true))
        #expect(await source.snapshot()[awakeKey] == .bool(true))
        await source.stop()
    }

    @Test func quittingIntermezzoClearsBothFlagsAndStopEndsThePolling() async throws {
        let (fake, clock) = (FakeIntermezzo(), ManualClock())
        fake.set(IntermezzoState(running: true, breakVisible: true, awake: true))
        let (source, stream) = try await started(fake, clock: clock)
        var iterator = stream.makeAsyncIterator()
        fake.set(IntermezzoState())                               // aplikacja zamknięta
        clock.advance(by: .seconds(2))
        let update = await iterator.next()
        #expect(update?.values[breakKey] == .bool(false) && update?.values[awakeKey] == .bool(false))
        await source.stop()
        fake.set(IntermezzoState(running: true, awake: true))
        clock.advance(by: .seconds(10))
        #expect(await source.snapshot()[awakeKey] == .bool(false))
    }

    @Test func systemProbeNeverCrashesAndReportsConsistentState() {
        let state = SystemIntermezzoProbe().probe()
        if !state.running { #expect(!state.breakVisible && !state.awake) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct BLEDiscoveryTests {
    @Test func collectsNamedDevicesStrongestFirstWithTheirBestSignal() async throws {
        let scanner = FakeScanner()
        let clock = ManualClock()
        let task = Task { try await BLEDiscovery.scan(with: scanner, duration: .seconds(5), clock: clock) }
        while !scanner.isScanning { await Task.yield() }
        scanner.advertise("Tag A", rssi: -80)
        scanner.advertise("Tag A", rssi: -60)                   // zostaje najsilniejszy
        scanner.advertise("Tag A", rssi: -90)
        scanner.advertise("Zegarek", rssi: -50)
        scanner.advertise(nil, rssi: -30)                       // bez nazwy: pomijane
        scanner.advertise("  ", rssi: -30)
        scanner.advertise("Tag B", rssi: -60)                   // remis sygnału: alfabetycznie
        clock.advance(by: .seconds(5))
        let found = try await task.value
        #expect(found == [BLEFound(name: "Zegarek", rssi: -50), BLEFound(name: "Tag A", rssi: -60), BLEFound(name: "Tag B", rssi: -60)])
        #expect(!scanner.isScanning)                            // skaner zatrzymany po skanowaniu
    }

    @Test func scannerFailureSurfacesWithoutLeavingTheScannerRunning() async {
        let scanner = FakeScanner()
        scanner.failure = .denied(.bluetooth)
        await #expect(throws: SourceError.denied(.bluetooth)) {
            _ = try await BLEDiscovery.scan(with: scanner, duration: .seconds(1), clock: ManualClock())
        }
        #expect(!scanner.isScanning)
    }

    @Test func cancellationStopsTheScanner() async {
        let scanner = FakeScanner()
        let clock = ManualClock()
        let task = Task { try await BLEDiscovery.scan(with: scanner, duration: .seconds(60), clock: clock) }
        while !scanner.isScanning { await Task.yield() }
        task.cancel()
        _ = try? await task.value
        #expect(!scanner.isScanning)
    }
}
