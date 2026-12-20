import AppKit
import CoreAudio
import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakeIdle: IdleProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    private var reads = 0
    func idleSeconds() -> TimeInterval { lock.withLock { reads += 1; return seconds } }
    func set(_ value: TimeInterval) { lock.withLock { seconds = value } }
    var readCount: Int { lock.withLock { reads } }
}

private final class QuietEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { handler = onChange } }
    func stop() { lock.withLock { handler = nil } }
    func fire() { lock.withLock { handler }?() }
}

@Suite(.timeLimit(.minutes(1))) struct IdleSourceTests {
    private func make(_ thresholds: [String: Duration], idle: FakeIdle, clock: ManualClock, environment: QuietEnvironment = QuietEnvironment()) -> IdleSource {
        IdleSource(thresholds: thresholds, provider: idle, environment: environment, clock: clock)
    }

    private func stream() -> (AsyncStream<StateUpdate>, @Sendable (StateUpdate) -> Void) {
        let (s, c) = AsyncStream<StateUpdate>.makeStream()
        return (s, { c.yield($0) })
    }

    @Test func snapshotReflectsCurrentIdleTime() async {
        let idle = FakeIdle(), source = make(["a": .seconds(60), "b": .seconds(600)], idle: idle, clock: ManualClock())
        idle.set(120)
        #expect(await source.snapshot() == [IdleSource.key("a"): .bool(true), IdleSource.key("b"): .bool(false)])
        #expect(source.provides == ["idle.*"])
    }

    @Test func becomesIdleExactlyAtTheThresholdWithoutPollingBefore() async throws {
        let idle = FakeIdle(), clock = ManualClock()
        let source = make(["a": .seconds(60)], idle: idle, clock: clock)
        let (updates, emit) = stream()
        try await source.start(emit: emit)
        let readsAfterStart = idle.readCount

        clock.advance(by: .seconds(59))
        #expect(idle.readCount == readsAfterStart)               // żadnego odpytywania przed progiem
        idle.set(60)
        clock.advance(by: .seconds(1))
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next()?.values[IdleSource.key("a")] == .bool(true))
        await source.stop()
    }

    @Test func returnIsDetectedByShortPollingOnlyWhileIdle() async throws {
        let idle = FakeIdle(), clock = ManualClock()
        let source = make(["a": .seconds(60)], idle: idle, clock: clock)
        let (updates, emit) = stream()
        try await source.start(emit: emit)
        var iterator = updates.makeAsyncIterator()

        idle.set(60)
        clock.advance(by: .seconds(60))
        #expect(await iterator.next()?.values[IdleSource.key("a")] == .bool(true))

        idle.set(61)                                              // nadal bezczynny: kolejne sprawdzenie nic nie zmienia
        clock.advance(by: .seconds(2))
        idle.set(0)                                               // użytkownik wrócił
        clock.advance(by: .seconds(2))
        #expect(await iterator.next()?.values[IdleSource.key("a")] == .bool(false))
        await source.stop()
    }

    @Test func nextTimerCountsOnlyTheRemainingTime() async throws {
        let idle = FakeIdle(), clock = ManualClock()
        idle.set(40)                                              // użytkownik jest już 40 s bezczynny przy starcie
        let source = make(["a": .seconds(60)], idle: idle, clock: clock)
        let (updates, emit) = stream()
        try await source.start(emit: emit)
        idle.set(60)
        clock.advance(by: .seconds(20))                           // 60 − 40 = 20 s do progu
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next()?.values[IdleSource.key("a")] == .bool(true))
        await source.stop()
    }

    @Test func wakeNotificationRechecksImmediately() async throws {
        let idle = FakeIdle(), clock = ManualClock(), environment = QuietEnvironment()
        let source = make(["a": .seconds(60)], idle: idle, clock: clock, environment: environment)
        let (updates, emit) = stream()
        try await source.start(emit: emit)
        idle.set(500)                                             // Mac spał dłużej niż próg
        environment.fire()
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next()?.values[IdleSource.key("a")] == .bool(true))
        await source.stop()
    }

    @Test func emptyThresholdListDoesNothing() async throws {
        let idle = FakeIdle()
        let source = make([:], idle: idle, clock: ManualClock())
        try await source.start { _ in }
        #expect(idle.readCount == 0)
        #expect(await source.snapshot().isEmpty)
    }

    @Test func stopCancelsTheTimer() async throws {
        let idle = FakeIdle(), clock = ManualClock()
        let source = make(["a": .seconds(60)], idle: idle, clock: clock)
        let counter = CountingEmit()
        try await source.start(emit: counter.emit)
        await source.stop()
        idle.set(100)
        clock.advance(by: .seconds(120))
        #expect(counter.count == 0)
    }
}

private final class CountingEmit: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    var emit: @Sendable (StateUpdate) -> Void { { [self] _ in lock.withLock { value += 1 } } }
}

private final class FakeMouse: MouseProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (Int, Int) -> Void)?
    private(set) var unregisterCount = 0
    var failure: SourceError?
    func register(onClick: @escaping @Sendable (Int, Int) -> Void) throws {
        if let failure { throw failure }
        lock.withLock { handler = onClick }
    }
    func unregister() { lock.withLock { unregisterCount += 1; handler = nil } }
    func click(_ button: Int, _ modifiers: Int = 0) { lock.withLock { handler }?(button, modifiers) }
    var isRegistered: Bool { lock.withLock { handler != nil } }
}

@Suite struct MouseSourceTests {
    @Test func matchRequiresButtonAndExactModifiers() {
        let match = MouseMatch(button: 2, modifiers: HotKey.option)
        #expect(match.matches(button: 2, modifiers: HotKey.option))
        #expect(!match.matches(button: 2, modifiers: 0))
        #expect(!match.matches(button: 2, modifiers: HotKey.option | HotKey.shift))
        #expect(!match.matches(button: 1, modifiers: HotKey.option))
    }

    @Test func modifierMaskFromFlags() {
        #expect(MouseMatch.mask(from: [.command, .option]) == HotKey.command | HotKey.option)
        #expect(MouseMatch.mask(from: [.control, .shift]) == HotKey.control | HotKey.shift)
        #expect(MouseMatch.mask(from: []) == 0)
        #expect(MouseMatch.mask(from: [.capsLock, .function]) == 0)
    }

    @Test func clickCountsOnlyMatchingTriggers() async throws {
        let provider = FakeMouse()
        let source = MouseSource(matches: ["t-mid": MouseMatch(button: 2), "t-right": MouseMatch(button: 1)], provider: provider)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }
        var iterator = stream.makeAsyncIterator()

        provider.click(2)
        #expect(await iterator.next()?.values[MouseSource.key("t-mid")] == .int(1))
        provider.click(0)                                        // lewy: nic nie pasuje
        provider.click(1)
        #expect(await iterator.next()?.values[MouseSource.key("t-right")] == .int(1))
        provider.click(2)
        #expect(await iterator.next()?.values[MouseSource.key("t-mid")] == .int(2))
        #expect(await source.snapshot()[MouseSource.key("t-mid")] == .int(2))
    }

    @Test func emptyListDoesNotRegisterAndStopUnregisters() async throws {
        let provider = FakeMouse()
        let empty = MouseSource(matches: [:], provider: provider)
        try await empty.start { _ in }
        #expect(!provider.isRegistered)

        let source = MouseSource(matches: ["t-a": MouseMatch(button: 2)], provider: provider)
        try await source.start { _ in }
        #expect(provider.isRegistered)
        await source.stop()
        #expect(!provider.isRegistered)
    }

    @Test func registrationFailureSurfaces() async {
        let provider = FakeMouse()
        provider.failure = .unavailable("nie można nasłuchiwać kliknięć myszy")
        let source = MouseSource(matches: ["t-a": MouseMatch(button: 2)], provider: provider)
        await #expect(throws: SourceError.unavailable("nie można nasłuchiwać kliknięć myszy")) { try await source.start { _ in } }
    }
}

@Suite struct MusicTrackTests {
    @Test func encodeDecodeRoundTrip() {
        let track = MusicTrack(title: "Autumn Leaves", artist: "Miles Davis", album: "Kind of Blue", genre: "Jazz")
        #expect(MusicTrack.decode(track.encoded) == track)
    }

    @Test func tabsInFieldsDoNotBreakTheEncoding() {
        let track = MusicTrack(title: "A\tB", artist: "C", album: "D", genre: "E")
        #expect(MusicTrack.decode(track.encoded)?.title == "A B")
    }

    @Test func decodeRejectsEmptyAndMalformed() {
        #expect(MusicTrack.decode("") == nil)
        #expect(MusicTrack.decode("tylko\ttrzy\tpola") == nil)
    }

    @Test func playingNotificationGivesTrack() {
        let info: [AnyHashable: Any] = ["Player State": "Playing", "Name": "So What", "Artist": "Miles", "Album": "Kind", "Genre": "Jazz"]
        #expect(MusicTrack.playing(from: info) == MusicTrack(title: "So What", artist: "Miles", album: "Kind", genre: "Jazz"))
    }

    @Test func pausedStoppedAndIncompleteNotificationsGiveNothing() {
        #expect(MusicTrack.playing(from: ["Player State": "Paused", "Name": "X"]) == nil)
        #expect(MusicTrack.playing(from: ["Player State": "Stopped"]) == nil)
        #expect(MusicTrack.playing(from: ["Player State": "Playing"]) == nil)
        #expect(MusicTrack.playing(from: ["Player State": "Playing", "Name": ""]) == nil)
        #expect(MusicTrack.playing(from: nil) == nil)
    }

    @Test func spotifyWithoutGenreStillWorks() {
        let info: [AnyHashable: Any] = ["Player State": "Playing", "Name": "Song", "Artist": "Band", "Album": "LP"]
        #expect(MusicTrack.playing(from: info)?.genre == "")
    }
}

@Suite struct AudioOutputTests {
    @Test func infoRoundTripAndRejection() {
        let info = AudioOutputInfo(uid: "BuiltInSpeakerDevice", name: "Głośniki MacBooka", transport: "builtin")
        #expect(AudioOutputInfo.decode(info.encoded) == info)
        #expect(AudioOutputInfo.decode("") == nil)
        #expect(AudioOutputInfo.decode("tylko\tdwa") == nil)
        #expect(AudioOutputInfo.decode("\tnazwa\tbuiltin") == nil)
    }

    @Test func transportClassification() {
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: nil) == "builtin")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: 0x6864706E) == "headphones")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: 0x69737062) == "builtin")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeBluetooth, dataSource: nil) == "bluetooth")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeBluetoothLE, dataSource: nil) == "bluetooth")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeAirPlay, dataSource: nil) == "airplay")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeUSB, dataSource: nil) == "usb")
        #expect(AudioTransport.classify(transport: kAudioDeviceTransportTypeHDMI, dataSource: nil) == "other")
        #expect(AudioTransport.classify(transport: 0, dataSource: nil) == "other")
    }
}

@Suite struct PressureMappingTests {
    @Test func thermalStates() {
        #expect(SystemPressureProvider.thermalLevel(.nominal) == 0)
        #expect(SystemPressureProvider.thermalLevel(.fair) == 1)
        #expect(SystemPressureProvider.thermalLevel(.serious) == 2)
        #expect(SystemPressureProvider.thermalLevel(.critical) == 3)
    }

    @Test func memoryPressureLevels() {
        #expect(SystemPressureProvider.memoryLevel(sysctl: 1) == 0)
        #expect(SystemPressureProvider.memoryLevel(sysctl: 2) == 1)
        #expect(SystemPressureProvider.memoryLevel(sysctl: 4) == 2)
        #expect(SystemPressureProvider.memoryLevel(sysctl: 0) == 0)
    }

    @Test func providersPublishTheirKeys() {
        let keys = Set(SystemPressureProvider().state().keys)
        #expect(keys == [SystemStateKeys.thermalLevel, SystemStateKeys.memoryPressure])
        #expect(Set(SystemActivityProvider().state().keys).count == 5)
    }

    @Test func stage5KeysAreDeclared() {
        for key in [SystemStateKeys.musicTrack, SystemStateKeys.awayCount, SystemStateKeys.netInternet, SystemStateKeys.thermalLevel,
                    SystemStateKeys.memoryPressure, SystemStateKeys.audioOutput] {
            #expect(SystemStateKeys.all.contains(key), "\(key)")
        }
    }
}

@Suite struct FolderTargetTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("autoMate-target-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func directoryWatchesItself() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(FolderTarget.resolve(dir.path) == FolderTarget(watchPath: dir.path, onlyFile: nil))
    }

    @Test func existingFileWatchesItsParentFilteredToTheFile() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notatki.txt")
        try Data("x".utf8).write(to: file)
        let target = FolderTarget.resolve(file.path)
        #expect(target?.watchPath == dir.path)
        #expect(target?.onlyFile == (FolderTarget.realPath(dir.path) as NSString).appendingPathComponent("notatki.txt"))
        // FSEvents podaje ścieżki z /private/var, a katalog tymczasowy ma ścieżkę /var/…: filtr musi to uwzględniać.
        if dir.path.hasPrefix("/var/") { #expect(target?.onlyFile?.hasPrefix("/private/var/") == true) }
    }

    @Test func notYetExistingFileInExistingFolderIsWatchedForCreation() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = FolderTarget.resolve(dir.appendingPathComponent("jeszcze-nie-ma.txt").path)
        #expect(target?.watchPath == dir.path)
        #expect(target?.onlyFile?.hasSuffix("/jeszcze-nie-ma.txt") == true)
    }

    @Test func missingParentIsNotWatchable() {
        #expect(FolderTarget.resolve("/nie/ma/takiego/folderu/plik.txt") == nil)
        #expect(FolderTarget.resolve("/nie-ma-takiego-folderu-\(UUID().uuidString)") != nil)   // rodzic „/” istnieje: czekamy na utworzenie
    }

    @Test func systemWatcherReportsMissingFolderAsUnavailable() {
        #expect(throws: SourceError.self) {
            _ = try SystemFolderWatcher().watch(path: "/nie/ma/takiego/folderu/plik.txt") { _ in }
        }
    }
}

@Suite struct UsbCategoryTests {
    typealias I = UsbCategory.Interface

    @Test func hidProtocolsSeparateKeyboardFromMouse() {
        #expect(UsbCategory.classify(vendor: 1, name: "K", interfaces: [I(interfaceClass: 3, protocolCode: 1)]) == .keyboard)
        #expect(UsbCategory.classify(vendor: 1, name: "M", interfaces: [I(interfaceClass: 3, protocolCode: 2)]) == .mouse)
        #expect(UsbCategory.classify(vendor: 1, name: "H", interfaces: [I(interfaceClass: 3, protocolCode: 0)]) == .other)
    }

    @Test func massStorageVideoAudioPrinter() {
        #expect(UsbCategory.classify(vendor: 1, name: "", interfaces: [I(interfaceClass: 8)]) == .storage)
        #expect(UsbCategory.classify(vendor: 1, name: "", interfaces: [I(interfaceClass: 14)]) == .camera)
        #expect(UsbCategory.classify(vendor: 1, name: "", interfaces: [I(interfaceClass: 1)]) == .audio)
        #expect(UsbCategory.classify(vendor: 1, name: "", interfaces: [I(interfaceClass: 7)]) == .printer)
    }

    @Test func appleHandsetsAreRecognisedByVendorAndName() {
        #expect(UsbCategory.classify(vendor: 0x05ac, name: "iPhone", interfaces: [I(interfaceClass: 255)]) == .phone)
        #expect(UsbCategory.classify(vendor: 0x1234, name: "iPhone clone", interfaces: []) == .other)
        #expect(UsbCategory.classify(vendor: 0x05ac, name: "Magic Keyboard", interfaces: [I(interfaceClass: 3, protocolCode: 1)]) == .keyboard)
    }

    @Test func compositeDeviceTakesFirstDeclaredCategory() {
        let composite = [I(interfaceClass: 14), I(interfaceClass: 3, protocolCode: 1)]
        #expect(UsbCategory.classify(vendor: 1, name: "", interfaces: composite) == .keyboard)
    }
}
