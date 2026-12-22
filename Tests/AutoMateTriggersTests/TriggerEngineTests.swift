import Foundation
import Testing
import AutoMateCore
import AutoMateRules
import AutoMateSources
@testable import AutoMateTriggers

@Suite("TriggerEngine", .timeLimit(.minutes(1)))
struct TriggerEngineTests {
    private let executor = FakeExecutor()
    private let store = StateStore()
    private let clock = ManualClock()
    private let runLog = RunLog()
    private let time = Box(Date(timeIntervalSince1970: 1_000_000))
    private let locked = Box(false)

    private func vpn(
        _ name: String = "VPN", services: [String] = ["A", "B"], events: Set<TriggerEvent> = [.connected],
        includeDetail: Bool = true, cooldown: Duration = .zero, runWhenLocked: Bool = true,
        enabled: Bool = true, action: TriggerAction = TriggerAction(shortcut: ShortcutRef(name: "S"))
    ) -> Trigger {
        Trigger(
            name: name, enabled: enabled, runWhenLocked: runWhenLocked, cooldown: cooldown,
            kind: .vpn(services: services.map { NamedRef(id: $0, name: $0) }), events: events,
            includeDetail: includeDetail, defaultAction: action)
    }

    /// Wyzwalacz-wartownik: po jego wykonaniu silnik przetworzył wszystkie wcześniejsze partie.
    /// Rodzaj `window` celowo: detektor odpala go także bez klucza po starej stronie, więc synchronizacja
    /// działa również bez bazy, a mutacja bazy kończy się porażką asercji, a nie zawieszeniem testu.
    private let sentinel = Trigger(
        name: "~", kind: .window(app: nil, title: TextPattern(mode: .equals, value: "S")),
        events: [.matched, .unmatched],
        defaultAction: TriggerAction(notify: NotifyTemplate(title: "S", body: "")))

    private func makeEngine(
        _ triggers: [Trigger], registry: SourceRegistry? = nil, clock: (any Clock<Duration>)? = nil
    ) async -> TriggerEngine {
        await set("window.title", "-")
        let time = self.time, locked = self.locked
        return TriggerEngine(
            triggers: triggers + [sentinel], store: store, registry: registry ?? SourceRegistry(store: store),
            executor: executor, runLog: runLog, clock: clock ?? self.clock,
            now: { time.current }, isLocked: { locked.current })
    }

    private func set(_ key: StateKey, _ value: StateValue) async {
        await store.apply(.set(key, value), source: "test")
    }

    private func active(_ names: String...) async { await set("vpn.active", .set(Set(names))) }

    /// Synchronizacja: silnik przetworzył wszystko, co zapisano wcześniej, i łańcuchy akcji są puste.
    private func settle(_ round: Int, _ engine: TriggerEngine) async {
        await ping(round)
        await engine.idle()
    }

    /// Jak `settle`, ale bez czekania na łańcuchy (uśpione opóźnienie aplikacji by je zablokowało).
    private func ping(_ round: Int) async {
        await set("window.title", .string(round % 2 == 1 ? "S" : "-"))
        await executor.wait { $0.filter { $0.hasPrefix("~>") }.count >= round }
    }

    private var visible: [String] { executor.entries.filter { !$0.hasPrefix("~>") } }

    @Test func intermezzoActionBecomesAnActionSpecAlongsideTheShortcut() async {
        await active()
        let t = vpn(services: ["A"], action: TriggerAction(shortcut: ShortcutRef(name: "S"), intermezzo: "postpone/10m"))
        let engine = await makeEngine([t])
        await engine.start()
        await active("A")
        await settle(1, engine)
        #expect(visible == ["VPN>sc:S:connected\nA", "VPN>im:postpone/10m"])
        await engine.stop()
    }

    @Test func baselineDoesNotFire() async {
        await active("A")
        let engine = await makeEngine([vpn()])
        await engine.start()
        await settle(1, engine)
        #expect(visible.isEmpty)

        await active("A", "B")
        await settle(2, engine)
        #expect(visible == ["VPN>sc:S:connected\nB"])
        await engine.stop()
    }

    @Test func twoVPNsTwoRuns() async {
        await active()
        let t = vpn()
        let engine = await makeEngine([t])
        await engine.start()
        await active("A", "B")
        await settle(1, engine)
        #expect(visible == ["VPN>sc:S:connected\nA", "VPN>sc:S:connected\nB"])
        #expect(await runLog.last(for: t.id)?.detail == "B")
        await engine.stop()
    }

    private func cooldownRuns(_ cooldown: Duration) async -> Int {
        await active()
        let t = vpn(services: ["A"], cooldown: cooldown)
        let engine = await makeEngine([t])
        await engine.start()
        let start = time.current
        var round = 0
        for offset in [0.0, 5, 11] {
            time.current = start.addingTimeInterval(offset)
            await active("A")
            round += 1
            await settle(round, engine)
            await active()
            round += 1
            await settle(round, engine)
        }
        await engine.stop()
        #expect(await runLog.last(for: t.id)?.at == start.addingTimeInterval(11))
        return visible.count
    }

    @Test func cooldownSuppresses() async {
        #expect(await cooldownRuns(.seconds(10)) == 2)
    }

    @Test func zeroCooldownRunsEveryTime() async {
        #expect(await cooldownRuns(.zero) == 3)
    }

    /// „Każde zdarzenie osobno”: cooldown jednego VPN-a nie może połknąć drugiego.
    @Test func twoVPNsWithinCooldownBothFire() async {
        await active()
        let t = vpn(services: ["A", "B"], cooldown: .seconds(60))
        let engine = await makeEngine([t])
        await engine.start()

        await active("A")
        await settle(1, engine)
        await active("A", "B")
        await settle(2, engine)
        #expect(visible == ["VPN>sc:S:connected\nA", "VPN>sc:S:connected\nB"])

        // Ten sam element w oknie cooldownu nadal jest tłumiony.
        await active("B")
        await settle(3, engine)
        await active("A", "B")
        await settle(4, engine)
        #expect(visible.count == 2)
        await engine.stop()
    }

    /// Cofnięty zegar (ujemny upływ) nie może tłumić dowolnie długo.
    @Test func clockMovedBackExpiresCooldown() async {
        await active()
        let t = vpn(services: ["A"], cooldown: .seconds(60))
        let engine = await makeEngine([t])
        await engine.start()
        await active("A")
        await settle(1, engine)
        await active()
        await settle(2, engine)

        time.current = time.current.addingTimeInterval(-3600)
        await active("A")
        await settle(3, engine)

        #expect(visible.count == 2)
        await engine.stop()
    }

    @Test func lockedSkipped() async {
        locked.current = true
        await active()
        let engine = await makeEngine([
            vpn("off", services: ["A"], runWhenLocked: false), vpn("on", services: ["A"], runWhenLocked: true),
        ])
        await engine.start()
        await active("A")
        await settle(1, engine)
        #expect(visible == ["on>sc:S:connected\nA"])
        await engine.stop()
    }

    @Test func failureRecordedAndOthersRun() async {
        await active()
        executor.fail("X", with: "kod wyjścia 1: nie ma")
        let x = vpn("X", services: ["A"])
        let y = vpn("Y", services: ["A"])
        let engine = await makeEngine([x, y])
        await engine.start()
        await active("A")
        await settle(1, engine)
        #expect(await runLog.last(for: x.id)?.outcome == .failed("kod wyjścia 1: nie ma"))
        #expect(await runLog.last(for: y.id)?.outcome == .ok)
        #expect(await runLog.last(for: y.id)?.event == .connected)
        await engine.stop()
    }

    @Test func shortcutAndNotifyBothRunFirstFailureWins() async {
        await active()
        executor.fail("X", with: "zle")
        let x = vpn("X", services: ["A"], action: TriggerAction(
            shortcut: ShortcutRef(name: "S"), notify: NotifyTemplate(title: "t", body: "b")))
        let engine = await makeEngine([x])
        await engine.start()
        await active("A")
        await settle(1, engine)
        #expect(visible == ["X>sc:S:connected\nA", "X>notify:t|b"])
        #expect(await runLog.last(for: x.id)?.outcome == .failed("zle"))
        await engine.stop()
    }

    @Test func emptyActionRecordsNothing() async {
        await active()
        let x = vpn("X", services: ["A"], action: TriggerAction())
        let engine = await makeEngine([x])
        await engine.start()
        await active("A")
        await settle(1, engine)
        #expect(visible.isEmpty)
        #expect(await runLog.last(for: x.id) == nil)
        await engine.stop()
    }

    @Test func disabledTriggerNotRetained() async {
        let source = StubSource(provides: ["vpn.active"], snapshot: ["vpn.active": .set([])])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = await makeEngine([vpn(enabled: false)], registry: registry)
        await engine.start()
        #expect(source.startCount == 0)
        await engine.stop()
    }

    @Test func appDelayUsesClock() async {
        await set("app.running_all", .set([]))
        let app = Trigger(
            name: "App", kind: .app(apps: [NamedRef(id: "com.a", name: "A")], delay: .seconds(1)),
            events: [.launched], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let engine = await makeEngine([app])
        await engine.start()
        await set("app.running_all", .set(["com.a"]))
        await ping(1)
        #expect(visible.isEmpty)

        clock.advance(by: .seconds(1))
        await executor.wait { $0.contains("App>sc:S:launched") }
        #expect(visible == ["App>sc:S:launched"])
        await engine.stop()
    }

    // MARK: - Audio: minimalny czas odtwarzania

    private func audioTrigger(_ minPlaying: Duration, events: Set<TriggerEvent> = [.startPlaying, .stopPlaying]) -> Trigger {
        Trigger(
            name: "Audio", kind: .audio(minPlaying: minPlaying), events: events,
            defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
    }

    private func audioBaseline() async {
        await set("audio.playing", .bool(false))
        await set("audio.recording", .bool(false))
    }

    @Test func longSoundFiresStartAfterMinTimeAndThenStop() async {
        await audioBaseline()
        let engine = await makeEngine([audioTrigger(.seconds(5))])
        await engine.start()
        await set("audio.playing", .bool(true))
        await ping(1)
        #expect(visible.isEmpty)                          // start czeka na upływ minimalnego czasu

        time.current = time.current.addingTimeInterval(10)
        clock.advance(by: .seconds(5))
        await executor.wait { $0.contains("Audio>sc:S:startPlaying") }

        await set("audio.playing", .bool(false))
        await ping(2)
        await executor.wait { $0.contains("Audio>sc:S:stopPlaying") }
        #expect(visible == ["Audio>sc:S:startPlaying", "Audio>sc:S:stopPlaying"])
        await engine.stop()
    }

    @Test func shortSoundFiresNeitherStartNorStop() async {
        await audioBaseline()
        let engine = await makeEngine([audioTrigger(.seconds(5))])
        await engine.start()
        await set("audio.playing", .bool(true))
        await ping(1)
        time.current = time.current.addingTimeInterval(2)
        await set("audio.playing", .bool(false))          // dźwięk systemowy: 2 s
        await ping(2)
        clock.advance(by: .seconds(5))
        await engine.idle()
        #expect(visible.isEmpty)
        await engine.stop()
    }

    /// Pominięty krótki dźwięk nie zużywa odczekania: długi dźwięk tuż po nim ma się odpalić.
    @Test func aSkippedShortSoundDoesNotStartTheCooldown() async {
        await audioBaseline()
        var trigger = audioTrigger(.seconds(5), events: [.startPlaying])
        trigger.cooldown = .seconds(600)
        let engine = await makeEngine([trigger])
        await engine.start()
        await set("audio.playing", .bool(true))
        await ping(1)
        time.current = time.current.addingTimeInterval(2)
        await set("audio.playing", .bool(false))          // dźwięk systemowy: 2 s
        await ping(2)
        clock.advance(by: .seconds(5))
        await engine.idle()
        await set("audio.playing", .bool(true))           // zaraz potem właściwe odtwarzanie
        await ping(3)
        time.current = time.current.addingTimeInterval(10)
        clock.advance(by: .seconds(5))
        await executor.wait { $0.contains("Audio>sc:S:startPlaying") }
        #expect(visible == ["Audio>sc:S:startPlaying"])
        await engine.stop()
    }

    @Test func zeroMinPlayingFiresImmediately() async {
        await audioBaseline()
        let engine = await makeEngine([audioTrigger(.zero)])
        await engine.start()
        await set("audio.playing", .bool(true))
        await ping(1)
        await engine.idle()
        await set("audio.playing", .bool(false))
        await ping(2)
        await engine.idle()
        #expect(visible == ["Audio>sc:S:startPlaying", "Audio>sc:S:stopPlaying"])
        await engine.stop()
    }

    @Test func recordingIgnoresMinPlayingTime() async {
        await audioBaseline()
        let engine = await makeEngine([audioTrigger(.seconds(30), events: [.startRecording, .stopRecording])])
        await engine.start()
        await set("audio.recording", .bool(true))
        await ping(1)
        await engine.idle()
        await set("audio.recording", .bool(false))
        await ping(2)
        await engine.idle()
        #expect(visible == ["Audio>sc:S:startRecording", "Audio>sc:S:stopRecording"])
        await engine.stop()
    }

    @Test func stopWithoutKnownStartStillFires() async {
        await set("audio.playing", .bool(true))           // gra od startu silnika: czas startu nieznany
        await set("audio.recording", .bool(false))
        let engine = await makeEngine([audioTrigger(.seconds(5), events: [.stopPlaying])])
        await engine.start()
        await set("audio.playing", .bool(false))
        await ping(1)
        await engine.idle()
        #expect(visible == ["Audio>sc:S:stopPlaying"])
        await engine.stop()
    }

    @Test func notifyTokensRendered() async {
        await active()
        let t = vpn("VPN praca", services: ["WARSZTAT"], action: TriggerAction(
            notify: NotifyTemplate(title: "{trigger}: {detail} {event}", body: "")))
        let engine = await makeEngine([t])
        await engine.start()
        await active("WARSZTAT")
        await settle(1, engine)
        #expect(visible == ["VPN praca>notify:VPN praca: WARSZTAT connected|"])
        await engine.stop()
    }

    @Test func aSpeakActionIsRenderedWithSenderAndTextButTheTextStaysOutOfTheRunLog() async {
        await set("messages.count", .int(0))
        let t = Trigger(
            name: "SMS", kind: .messageReceived(MessageSpec(anySender: true)), events: [.received],
            defaultAction: TriggerAction(speak: SpeakTemplate(text: "Od {item}: {detail}", voice: "Zosia", device: NamedRef(id: "uid-1", name: "AirPods"))))
        let engine = await makeEngine([t])
        await engine.start()
        await store.apply(StateUpdate(set: ["messages.count": .int(1), "messages.last": .string("a@x.pl\tTajna treść")]), source: "test")
        await settle(1, engine)
        #expect(visible == ["SMS>say:Od a@x.pl: Tajna treść|Zosia|uid-1"])
        let run = await runLog.last(for: t.id)
        #expect(run?.event == .received && run?.outcome == .ok)
        #expect(run?.detail == nil)                                    // treść wiadomości nie trafia do trwałego dziennika
        await engine.stop()
    }

    private func copy(_ count: Int) async {
        await store.apply(StateUpdate(set: [
            ClipboardSource.countKey: .int(count), ClipboardSource.lastKey: .string(ClipboardCopy(kind: .text).encoded),
        ]), source: "test")
    }

    @Test func aCopyFiresEveryClipboardTriggerButTheirOwnCopiesDoNotLoop() async {
        func clip(_ name: String) -> Trigger {
            Trigger(name: name, kind: .clipboard(ClipboardSpec()), events: [.copied], includeDetail: true,
                    defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        }
        await copy(0)
        let engine = await makeEngine([clip("A"), clip("B")])
        await engine.start()
        await copy(1)
        await settle(1, engine)
        #expect(Set(visible) == ["A>sc:S:copied\ntext", "B>sc:S:copied\ntext"])

        await copy(2)                                     // skrót sam zmienił schowek
        await settle(2, engine)
        #expect(visible.count == 2)

        time.current = time.current.addingTimeInterval(TriggerEngine.clipboardQuietPeriod)
        await copy(3)
        await settle(3, engine)
        #expect(visible.count == 4)
        await engine.stop()
    }

    @Test func aReminderPassesItsTitleAndListToTheAction() async throws {
        let t = Trigger(
            name: "P", kind: .reminder(ReminderSpec()), events: [.completed],
            defaultAction: TriggerAction(notify: NotifyTemplate(title: "{item}", body: "{detail}")))
        let match = try #require(t.reminderMatch)
        await set(match.completedKey, .set([]))
        let engine = await makeEngine([t])
        await engine.start()
        await set(match.completedKey, .set([ReminderElement(key: "1@5", list: "Zakupy", title: "Mleko").encoded]))
        await settle(1, engine)
        #expect(visible == ["P>notify:Zakupy|Mleko"])
        await engine.stop()
    }

    @Test func stopReleasesLease() async {
        let source = StubSource(provides: ["vpn.active"], snapshot: ["vpn.active": .set([])])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = await makeEngine([vpn()], registry: registry)
        await engine.start()
        #expect(source.startCount == 1)
        await engine.stop()
        #expect(source.stopCount == 1)
    }

    @Test func stopCancelsPendingRunWithoutRecording() async {
        await set("app.running_all", .set([]))
        let app = Trigger(
            name: "App", kind: .app(apps: [NamedRef(id: "com.a", name: "A")], delay: .seconds(1)),
            events: [.launched], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let engine = await makeEngine([app])
        await engine.start()
        await set("app.running_all", .set(["com.a"]))
        await ping(1)
        await engine.stop()
        clock.advance(by: .seconds(1))
        await engine.idle()
        #expect(visible.isEmpty)
        #expect(await runLog.last(for: app.id) == nil)
    }

    /// Wynik akcji przerwanej przez `stop()` (most zwraca wtedy „anulowano”) nie trafia do dziennika.
    @Test func stopDuringActionDoesNotRecord() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.fail("X", with: "anulowano")
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A"])
        let engine = await makeEngine([x])
        await engine.start()
        let run = Task { await engine.runNow(x.id, event: .connected, detail: "A") }
        await executor.wait { $0.contains("X>sc:S:connected\nA") }
        await engine.stop()
        open.finish()
        await run.value
        #expect(await runLog.last(for: x.id) == nil)
    }

    /// `stop()` musi przejść przez cały łańcuch: anulowanie samego ogona zostawiłoby wcześniejsze
    /// uruchomienie, które po opóźnieniu wykonałoby skrót i zapisało wynik.
    @Test func stopCancelsWholeChain() async {
        await set("app.running_all", .set([]))
        let app = Trigger(
            name: "App", kind: .app(apps: [NamedRef(id: "com.a", name: "A")], delay: .seconds(1)),
            events: [.launched, .quit], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let engine = await makeEngine([app])
        await engine.start()
        await set("app.running_all", .set(["com.a"]))
        await set("app.running_all", .set([]))
        await ping(1)
        await engine.stop()
        clock.advance(by: .seconds(1))
        await engine.idle()
        #expect(visible.isEmpty)
        #expect(await runLog.last(for: app.id) == nil)
    }

    /// Baza ma znaczenie tylko dla rodzaju `window`: bez niej „już pasujący” tytuł dałby `matched`.
    @Test func windowAlreadyMatchingAtStartDoesNotFire() async {
        let t = Trigger(
            name: "W", kind: .window(app: nil, title: TextPattern(mode: .contains, value: "Doc")),
            events: [.matched], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let engine = await makeEngine([t])
        await set("window.title", "Doc 1")
        await set("app.frontmost.bundle_id", "com.a")
        await engine.start()

        await set("app.frontmost.bundle_id", "com.b")
        await set("window.title", "Doc 2")
        await settle(1, engine)                       // tytuł "S": wartownik, W przestaje pasować
        #expect(visible.isEmpty)

        await set("window.title", "Doc 3")            // kontrola: W nadal działa
        await executor.wait { $0.contains("W>sc:S:matched") }
        await engine.stop()
    }

    /// Bez `advance`: zegar notuje każde uśpienie i wraca od razu, więc błąd to porażka asercji, nie zawieszenie.
    @Test func runNowSkipsAppDelay() async {
        let recording = RecordingClock()
        let app = Trigger(
            name: "App", kind: .app(apps: [NamedRef(id: "com.a", name: "A")], delay: .seconds(1)),
            events: [.launched], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let engine = await makeEngine([app], clock: recording)
        await engine.runNow(app.id, event: .launched, detail: "com.a")
        #expect(recording.sleeps.current == 0)
        #expect(visible == ["App>sc:S:launched"])
        #expect(await runLog.last(for: app.id)?.outcome == .ok)
    }

    @Test func runNowDoesNotSetCooldown() async {
        await active()
        let t = vpn("X", services: ["A"], cooldown: .seconds(100))
        let engine = await makeEngine([t])
        await engine.start()
        await engine.runNow(t.id, event: .connected, detail: "A")
        await active("A")                             // to samo zdarzenie tuż po ręcznym uruchomieniu
        await settle(1, engine)
        #expect(visible == ["X>sc:S:connected\nA", "X>sc:S:connected\nA"])
        await engine.stop()
    }

    @Test func runNowWorksOnDisabledTrigger() async {
        let t = vpn("X", services: ["A"], enabled: false)
        let engine = await makeEngine([t])
        await engine.runNow(t.id, event: .connected, detail: "A")
        #expect(visible == ["X>sc:S:connected\nA"])
        #expect(await runLog.last(for: t.id)?.outcome == .ok)
    }

    @Test func runNowWorksAfterStop() async {
        let t = vpn("X", services: ["A"])
        let engine = await makeEngine([t])
        await engine.start()
        await engine.stop()
        await engine.runNow(t.id, event: .connected, detail: "A")
        #expect(visible == ["X>sc:S:connected\nA"])
        #expect(await runLog.last(for: t.id)?.outcome == .ok)
    }

    @Test func runNowIgnoresCooldownAndLock() async {
        locked.current = true
        let t = vpn("X", services: ["A"], cooldown: .seconds(100), runWhenLocked: false)
        let engine = await makeEngine([t])
        await engine.runNow(t.id, event: .connected, detail: "A")
        await engine.runNow(t.id, event: .connected, detail: "A")
        #expect(visible == ["X>sc:S:connected\nA", "X>sc:S:connected\nA"])
        #expect(await runLog.last(for: t.id)?.outcome == .ok)
    }

    // MARK: - Dzierżawa

    @Test("pusta lista wyzwalaczy nie bierze dzierżawy: odmówione źródło nie dostaje dodatkowych prób startu")
    func emptyTriggersDoNotRetryDeniedSource() async {
        let denied = DeniedSource()
        let registry = SourceRegistry(store: store)
        await registry.register(denied)
        await registry.retain(["vpn.active"])
        let attempts = denied.attempts
        let engine = TriggerEngine(triggers: [], store: store, registry: registry, executor: executor, runLog: runLog)

        await engine.start()
        await engine.stop()

        #expect(denied.attempts == attempts)
    }

    @Test("wyłączony wyzwalacz też nie bierze dzierżawy")
    func disabledTriggersDoNotRetryDeniedSource() async {
        let denied = DeniedSource()
        let registry = SourceRegistry(store: store)
        await registry.register(denied)
        await registry.retain(["vpn.active"])
        let attempts = denied.attempts
        let engine = TriggerEngine(
            triggers: [vpn(enabled: false)], store: store, registry: registry, executor: executor, runLog: runLog)

        await engine.start()

        #expect(denied.attempts == attempts)
        await engine.stop()
    }

    @Test("przekazanie dzierżawy: stary silnik nie odpala, źródło działa dalej, następca zwalnia je przy stop")
    func leaseHandover() async throws {
        let source = StubSource(provides: ["vpn.*"], snapshot: ["vpn.active": .set([])])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let old = TriggerEngine(
            triggers: [vpn("stary")], store: store, registry: registry, executor: executor, runLog: runLog)
        let new = TriggerEngine(
            triggers: [vpn("nowy")], store: store, registry: registry, executor: executor, runLog: runLog)
        await old.start()

        await new.start(adopting: await old.stopHandingOverLease())

        #expect(source.startCount == 1)
        #expect(source.stopCount == 0)
        source.send(.set("vpn.active", .set(["A"])))
        await executor.wait { !$0.isEmpty }
        #expect(executor.entries.allSatisfy { $0.hasPrefix("nowy>") })

        await old.stop()                                  // spóźnione zatrzymanie nie zabiera dzierżawy następcy
        #expect(source.stopCount == 0)
        await new.stop()
        #expect(source.stopCount == 1)
    }

    // MARK: - Wymiana silnika przy zapisie

    private func replacementFor(_ triggers: [Trigger]) -> TriggerEngine {
        let time = self.time
        return TriggerEngine(
            triggers: triggers, store: store, registry: SourceRegistry(store: store), executor: executor,
            runLog: runLog, clock: clock, now: { time.current })
    }

    @Test("wymiana silnika nie przerywa trwającej akcji i zachowuje jej wynik")
    func replacementKeepsRunningAction() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        executor.fail("X", with: "zły wynik")
        let x = vpn("X", services: ["A"], action: TriggerAction(
            shortcut: ShortcutRef(name: "S"), notify: NotifyTemplate(title: "t", body: "b")))
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }

        let new = replacementFor([x])
        await new.start(adopting: await old.stopHandingOverLease())
        open.finish()
        await new.idle()

        #expect(visible.contains("X>notify:t|b"))         // druga akcja tego uruchomienia też doszła do skutku
        #expect(await runLog.last(for: x.id)?.outcome == .failed("zły wynik"))
        await new.stop()
    }

    @Test("wymiana silnika anuluje uruchomienia oczekujące w kolejce")
    func replacementDropsQueuedRuns() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A", "B"])
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }
        await active("A", "B")                             // czeka w łańcuchu za A
        await ping(1)

        let new = replacementFor([x])
        await new.start(adopting: await old.stopHandingOverLease())
        open.finish()
        await new.idle()

        #expect(visible == ["X>sc:S:connected\nA"])
        #expect(await runLog.last(for: x.id)?.detail == "A")
        await new.stop()
    }

    @Test("wymiana silnika anuluje też uruchomienie czekające na opóźnienie aplikacji")
    func replacementDropsDelayedRun() async {
        await set("app.running_all", .set([]))
        let app = Trigger(
            name: "App", kind: .app(apps: [NamedRef(id: "com.a", name: "A")], delay: .seconds(1)),
            events: [.launched], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
        let old = await makeEngine([app])
        await old.start()
        await set("app.running_all", .set(["com.a"]))
        await ping(1)

        let new = replacementFor([app])
        await new.start(adopting: await old.stopHandingOverLease())
        await new.idle()                                   // bez `advance`: anulowane, więc nie czeka na zegar

        clock.advance(by: .seconds(1))
        #expect(visible.isEmpty)
        await new.stop()
    }

    @Test("po wymianie nowe uruchomienie tego wyzwalacza czeka na akcję jeszcze trwającą")
    func replacementKeepsChainOrder() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A"], events: [.connected, .disconnected])
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }

        let new = replacementFor([x])
        await new.start(adopting: await old.stopHandingOverLease())
        #expect(await new.trackedRuns(of: x.id) == 1)     // trwające uruchomienie przejęte: następne ustawi się za nim
        let run = Task { await new.runNow(x.id, event: .disconnected, detail: "A") }
        await Task.yield()
        #expect(visible == ["X>sc:S:connected\nA"])
        open.finish()
        await run.value

        #expect(visible == ["X>sc:S:connected\nA", "X>sc:S:disconnected\nA"])
        await new.stop()
    }

    @Test("stopHandingOverRuns: oczekujące znikają, dzierżawa wolna, a trwającą przejmuje następca")
    func stopHandingOverRunsToSuccessor() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A", "B"])
        let source = StubSource(provides: ["vpn.*"], snapshot: ["vpn.active": .set([])])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = await makeEngine([x], registry: registry)
        await engine.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }
        await active("A", "B")
        await ping(1)

        let inFlight = await engine.stopHandingOverRuns()
        #expect(source.stopCount == 1)
        #expect(await engine.storedRunCount == 0)

        let new = replacementFor([x])
        await new.adopt(inFlight)
        #expect(await new.trackedRuns(of: x.id) >= 1)     // trwające A (B może jeszcze sprzątać)
        open.finish()
        await new.idle()

        #expect(visible == ["X>sc:S:connected\nA"])
        #expect(await runLog.last(for: x.id)?.detail == "A")
    }

    @Test("zakończone uruchomienia nie przechodzą do następcy")
    func finishedRunsAreNotHandedOver() async {
        await active()
        let x = vpn("X", services: ["A"])
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await settle(1, old)
        #expect(await old.storedRunCount >= 1)

        let inFlight = await old.stopHandingOverRuns()
        let new = replacementFor([x])
        await new.adopt(inFlight)
        #expect(await new.storedRunCount == 0)

        await old.start()
        await active()
        await active("A")
        await settle(2, old)
        let handover = await old.stopHandingOverLease()
        let next = replacementFor([x])
        await next.start(adopting: handover)
        #expect(await next.storedRunCount == 0)
        await next.stop()
    }

    @Test("akcja usuniętego wyzwalacza jest śledzona, dopóki trwa, a potem wpis znika")
    func deletedTriggerRunTrackedUntilFinished() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A"])
        let other = vpn("Y", services: ["A"], action: TriggerAction(notify: NotifyTemplate(title: "t", body: "b")))
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }

        let new = replacementFor([other])                  // X usunięty z pliku
        await new.adopt(await old.stopHandingOverRuns())
        #expect(await new.trackedRuns(of: x.id) == 1)
        open.finish()
        await new.idle()

        await new.runNow(other.id, event: .connected, detail: "A")   // dokładanie uruchomienia sprząta
        await new.idle()
        #expect(await new.trackedRuns(of: x.id) == 0)
        #expect(await new.storedRunCount == 1)
    }

    @Test("InFlightRuns.cancel przerywa, gdy nie ma następcy")
    func inFlightCancelWithoutSuccessor() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A"])
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }

        (await old.stopHandingOverRuns()).cancel()

        await executor.wait { $0.contains("X>anulowana") }
        #expect(executor.entries.contains("X>anulowana"))
        open.finish()
    }

    @Test("zwykłe zatrzymanie po wymianie przerywa także akcję przejętą od poprzednika")
    func stopAfterReplacementCancelsAdoptedRun() async {
        await active()
        let (gate, open) = AsyncStream<Void>.makeStream()
        executor.block("X", until: gate)
        let x = vpn("X", services: ["A"])
        let old = await makeEngine([x])
        await old.start()
        await active("A")
        await executor.wait { $0.contains("X>sc:S:connected\nA") }
        let new = replacementFor([x])
        await new.start(adopting: await old.stopHandingOverLease())

        await new.stop()
        await executor.wait { $0.contains("X>anulowana") }
        open.finish()
        await new.idle()

        #expect(await runLog.last(for: x.id) == nil)
    }

    @Test("stopHandingOverLease na zatrzymanym silniku nie ma czego oddać")
    func handoverWithoutStart() async {
        let engine = TriggerEngine(
            triggers: [vpn()], store: store, registry: SourceRegistry(store: store), executor: executor, runLog: runLog)
        #expect(await engine.stopHandingOverLease() == nil)
    }
}

@Suite struct RunLogTests {
    @Test func pruneDropsDeletedTriggers() async {
        let keep = UUID(), drop = UUID()
        let at = Date(timeIntervalSince1970: 1)
        let log = RunLog(initial: [
            keep: TriggerRun(triggerID: keep, event: .connected, detail: nil, at: at, outcome: .ok),
            drop: TriggerRun(triggerID: drop, event: .connected, detail: nil, at: at, outcome: .ok),
        ])
        #expect(await log.prune(keeping: [keep]))
        #expect(await log.all().keys.sorted { $0.uuidString < $1.uuidString } == [keep])
        #expect(await log.prune(keeping: [keep]) == false)
    }

    @Test func recordNotifiesAndStreams() async {
        let changes = Box<[[UUID: TriggerRun]]>([])
        let log = RunLog(onChange: { all in changes.current.append(all) })
        let updates = await log.updates()
        let id = UUID()
        let run = TriggerRun(triggerID: id, event: .connected, detail: "A", at: Date(timeIntervalSince1970: 0),
                             outcome: .failed("x"))
        await log.record(run)
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == run)
        #expect(await log.last(for: id) == run)
        #expect(await log.all() == [id: run])
        #expect(changes.current == [[id: run]])
    }

    @Test func runIsCodable() throws {
        let run = TriggerRun(triggerID: UUID(), event: .ended, detail: nil, at: Date(timeIntervalSince1970: 5),
                             outcome: .failed("kod 1"))
        let data = try JSONEncoder().encode(run)
        #expect(try JSONDecoder().decode(TriggerRun.self, from: data) == run)
    }
}

/// Źródło bez zgody: każda próba startu kończy się `denied` i jest liczona.
private final class DeniedSource: EventSource, @unchecked Sendable {
    let id = "denied"
    let provides: Set<StateKey> = ["vpn.*"]
    let requires: Set<Permission> = [.accessibility]
    let debounce: Duration = .zero
    private let lock = NSLock()
    private var count = 0

    var attempts: Int { lock.withLock { count } }

    func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        lock.withLock { count += 1 }
        throw SourceError.denied(.accessibility)
    }

    func stop() async {}
    func snapshot() async -> [StateKey: StateValue] { [:] }
}
