import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

// Regresje po przeglądzie kodu (2026-11-06): każdy test odtwarza scenariusz awarii z raportu recenzenta.

private let warsaw: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()

@Suite struct MusicPlayersTests {
    private let jazz = MusicTrack(title: "So What", artist: "Miles", album: "Kind", genre: "Jazz")
    private let rock = MusicTrack(title: "Back in Black", artist: "AC/DC", album: "BiB", genre: "Rock")

    @Test func pauseInAnotherPlayerDoesNotClearTheTrackThatKeepsPlaying() {
        var players = MusicPlayers()
        #expect(players.update(player: "music", track: jazz) == jazz.encoded)
        #expect(players.update(player: "spotify", track: nil) == jazz.encoded)       // Spotify spauzowany: Music gra dalej
        #expect(players.update(player: "music", track: nil) == "")                   // dopiero koniec ostatniego daje pusty tekst
    }

    @Test func theMostRecentlyStartedPlayerWinsAndTheOtherTakesOverWhenItStops() {
        var players = MusicPlayers()
        _ = players.update(player: "music", track: jazz)
        #expect(players.update(player: "spotify", track: rock) == rock.encoded)
        #expect(players.update(player: "spotify", track: nil) == jazz.encoded)       // Music nadal gra
    }
}

@Suite struct UsbCategoriesTests {
    typealias I = UsbCategory.Interface

    @Test func aMouseWithAKeyboardInterfaceIsBothAndFindableAsEither() {
        let composite = [I(interfaceClass: 3, protocolCode: 1), I(interfaceClass: 3, protocolCode: 2)]
        #expect(UsbCategory.categories(vendor: 1, name: "Mysz BT 3", interfaces: composite) == [.keyboard, .mouse])
        #expect(UsbCategory.categories(vendor: 1, name: "x", interfaces: []) == [.other])
        #expect(UsbCategory.categories(vendor: 0x05ac, name: "iPhone", interfaces: composite) == [.phone])
    }

    @Test func elementThirdFieldCarriesEveryCategory() {
        let device = SystemUSBProvider.Device(id: "1:2", name: "Mysz BT", categories: [.keyboard, .mouse])
        #expect(device.categoryField == "keyboard,mouse")
        #expect(device.category == .keyboard)
    }
}

@Suite struct TimeScheduleReviewTests {
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        warsaw.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// 2026-10-25 o 3:00 CEST zegar cofa się na 2:00 CET: godzina 2:xx wypada dwa razy.
    @Test func everyMinuteDoesNotGoSilentForAnHourWhenClocksFallBack() {
        let schedule = TimeSchedule(unit: .minutes, every: 1)
        var moment = Date(timeIntervalSince1970: date(10, 25, 0, 30).timeIntervalSince1970)
        var seen: [Date] = []
        while seen.count < 200, let following = schedule.next(after: moment, calendar: warsaw) {
            seen.append(following)
            moment = following
        }
        // Terminy rosną co minutę bez dziury (w czasie bezwzględnym), także przez powtórzoną godzinę.
        for (a, b) in zip(seen, seen.dropFirst()) where b.timeIntervalSince(a) != 60 { Issue.record("\(a) → \(b): \(b.timeIntervalSince(a)) s") }
    }

    @Test func hourlyKeepsTheSecondOccurrenceOfTheRepeatedHour() {
        let schedule = TimeSchedule(unit: .hours, every: 1, minute: 0)
        let afterFirstTwo = Date(timeIntervalSince1970: date(10, 25, 0, 30).timeIntervalSince1970)
        var moment = afterFirstTwo
        var gaps: [TimeInterval] = []
        for _ in 0..<6 {
            let following = schedule.next(after: moment, calendar: warsaw)!
            gaps.append(following.timeIntervalSince(moment))
            moment = following
        }
        #expect(gaps.dropFirst().allSatisfy { $0 == 3600 })       // 1:00, 2:00 CEST, 2:00 CET, 3:00, 4:00: co godzinę
    }
}

@Suite(.timeLimit(.minutes(1))) struct TimeSourceReviewTests {
    private final class Now: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ date: Date) { value = date }
        var date: Date { lock.withLock { value } }
        func set(_ d: Date) { lock.withLock { value = d } }
    }
    private final class Quiet: TimeEnvironmentProviding, @unchecked Sendable {
        func start(onChange: @escaping @Sendable () -> Void) {}
        func stop() {}
    }

    /// Mac przespał weekend przy harmonogramie „co minutę”: bez nadrabiania i bez tysięcy wyszukiwań.
    @Test func aLongSleepFiresAtMostOnceAndDoesNotCatchUpWithoutTheFlag() async throws {
        let start = warsaw.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 18, minute: 0, second: 5))!
        let now = Now(start)
        let clock = ManualClock()
        let source = TimeSource(
            schedules: ["a": TimeSchedule(unit: .minutes, every: 1)], environment: Quiet(), clock: clock, calendar: warsaw, now: { now.date })
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start { continuation.yield($0) }

        now.set(start.addingTimeInterval(60 * 3600))              // 60 h później, o pełnej minucie + 20 s (spóźnienie > 60 s: przegapiony)
        let wake = start.addingTimeInterval(60 * 3600 + 20)
        now.set(wake)
        clock.advance(by: .seconds(60))
        // Termin sprzed 20 s mieści się w tolerancji: dokładnie jedno odpalenie mimo tysięcy przespanych minut.
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.values["time.a.count"] == .int(1))
        await source.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct IdleSnapshotReviewTests {
    private final class Idle: IdleProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 0
        func idleSeconds() -> TimeInterval { lock.withLock { seconds } }
        func set(_ v: TimeInterval) { lock.withLock { seconds = v } }
    }
    private final class Quiet: TimeEnvironmentProviding, @unchecked Sendable {
        func start(onChange: @escaping @Sendable () -> Void) {}
        func stop() {}
    }

    @Test func snapshotReturnsThePublishedStateNotAFreshReading() async throws {
        let idle = Idle()
        let source = IdleSource(thresholds: ["a": .seconds(60)], provider: idle, environment: Quiet(), clock: ManualClock())
        try await source.start { _ in }
        idle.set(500)                                              // bez `evaluate`: źródło nie zdążyło tego opublikować
        #expect(await source.snapshot()[IdleSource.key("a")] == .bool(false))
        await source.stop()
    }
}

@Suite struct FileReaderReviewTests {
    @Test func aFifoIsNeverOpenedSoItCannotBlockTheRegistryChain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fifo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("pipe").path
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(SystemFileReader().readText(atPath: fifo) == nil)         // bez `open`, więc bez zawieszenia
        #expect(SystemFileReader().readText(atPath: dir.path) == nil)     // katalog to nie plik
    }
}

@Suite struct FolderClassifierReviewTests {
    @Test func anAtomicSaveOfAnExistingSeededFileIsModifiedNotAdded() {
        let classifier = FolderChangeClassifier()
        classifier.seed("/tmp/a.txt")
        let renamedOntoTarget = FolderChangeClassifier.renamed | FolderChangeClassifier.isFile
        #expect(classifier.classify(path: "/tmp/a.txt", flags: renamedOntoTarget, exists: true) == .modified)
        #expect(FolderChangeClassifier().classify(path: "/tmp/a.txt", flags: renamedOntoTarget, exists: true) == .added)
    }
}

@Suite struct NetworkFlagReviewTests {
    @Test func lockedFlagReportsWhetherItWasSet() {
        let flag = LockedFlag()
        #expect(!flag.isSet)
        #expect(flag.setOnce())
        #expect(flag.isSet && !flag.setOnce())
    }

    /// Pierwsza ścieżka po limicie czasu: zgłoszona jako zmiana (migawka ze startu miała wartość domyślną).
    @Test func aPathArrivingAfterTheTimeoutIsReportedAsAChange() async {
        let first = DispatchSemaphore(value: 0), seen = LockedFlag(), gaveUp = LockedFlag()
        let reported = Locked(0)
        _ = seen.setOnce()                                         // handler zdążył, ale po sygnale, na który nikt już nie czekał
        SystemLANProvider.awaitFirstPath(first, seen: seen, gaveUp: gaveUp, onChange: { reported.update { $0 += 1 } })
        for _ in 0..<50 where reported.value == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(gaveUp.isSet)
        #expect(reported.value == 1)
    }

    @Test func aPathArrivingInTimeIsNotReportedTwice() {
        let first = DispatchSemaphore(value: 0), seen = LockedFlag(), gaveUp = LockedFlag()
        first.signal()
        let reported = Locked(0)
        SystemLANProvider.awaitFirstPath(first, seen: seen, gaveUp: gaveUp, onChange: { reported.update { $0 += 1 } })
        #expect(!gaveUp.isSet && reported.value == 0)
    }
}
