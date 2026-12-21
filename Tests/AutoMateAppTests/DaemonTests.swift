import Foundation
import Testing
import AutoMateCore
import AutoMateRules
import AutoMateActions
import AutoMateSources
import AutoMateTriggers
@testable import AutoMateApp

@Suite("Daemon")
struct DaemonTests {
    private let log = ActionLog()

    private func config(_ rulesYAML: String? = nil) throws -> Configuration {
        try Configuration.parse(yaml: rulesYAML ?? """
        rules:
          - name: vpn-on
            when: { key: vpn.connected, is: true }
            on_enter: [ { shortcut: Wlaczono } ]
            on_exit: [ { shortcut: Wylaczono } ]
        """)
    }

    private func vpnStub(connected: Bool = false) -> StubSource {
        StubSource(id: "vpn", provides: ["vpn.*"], snapshot: ["vpn.connected": .bool(connected)])
    }

    @Test("zmiana ze źródła uruchamia akcję reguły, a źródło startuje dopiero na żądanie reguł")
    func endToEnd() async throws {
        let vpn = vpnStub()
        let daemon = Daemon(configuration: try config(), sources: [vpn], runner: log)
        #expect(vpn.startCount == 0)

        await daemon.start()
        #expect(vpn.startCount == 1)

        vpn.send(.set("vpn.connected", true))
        await log.wait { $0.contains("vpn-on>Wlaczono") }
        vpn.send(.set("vpn.connected", false))
        await log.wait { $0.contains("vpn-on>Wylaczono") }
        await daemon.stop()
    }

    @Test("źródło, którego nie żąda żadna reguła, w ogóle nie startuje (oszczędność baterii)")
    func unusedSourceStaysIdle() async throws {
        let vpn = vpnStub()
        let calendar = StubSource(id: "calendar", provides: ["calendar.*"])
        let daemon = Daemon(configuration: try config(), sources: [vpn, calendar], runner: log)

        await daemon.start()

        #expect(vpn.startCount == 1)
        #expect(calendar.startCount == 0)
        await daemon.stop()
    }

    @Test("stop() zatrzymuje źródła")
    func stopStopsSources() async throws {
        let vpn = vpnStub()
        let daemon = Daemon(configuration: try config(), sources: [vpn], runner: log)
        await daemon.start()

        await daemon.stop()

        #expect(vpn.stopCount == 1)
    }

    @Test("resync czyta stan źródeł ponownie (po wybudzeniu) i wyzwala reguły")
    func resyncPicksUpMissedChanges() async throws {
        let vpn = vpnStub()
        let daemon = Daemon(configuration: try config(), sources: [vpn], runner: log)
        await daemon.start()

        vpn.setSnapshot(["vpn.connected": .bool(true)])       // zmiana bez callbacku, jak w czasie snu
        await daemon.resync()

        await log.wait { $0.contains("vpn-on>Wlaczono") }
        await daemon.stop()
    }

    @Test("start() po stop() działa ponownie")
    func restart() async throws {
        let vpn = vpnStub()
        let daemon = Daemon(configuration: try config(), sources: [vpn], runner: log)
        await daemon.start()
        await daemon.stop()

        await daemon.start()
        vpn.send(.set("vpn.connected", true))
        await log.wait { $0.contains("vpn-on>Wlaczono") }
        #expect(vpn.startCount == 2)
        await daemon.stop()
    }

    @Test("log akcji nie zawiera treści skryptu ani wejścia skrótu (mogą być wrażliwe)")
    func actionSummaryHidesPayload() {
        #expect(LoggingRunner.summary(.appleScript("do shell script \"tajne\"")) == "applescript")
        #expect(LoggingRunner.summary(.shortcut(name: "Wycisz", input: "tajne")) == "shortcut \"Wycisz\"")
        #expect(LoggingRunner.summary(.notification(title: "Tytuł", body: "tajne")) == "notify")                 // tytuł bywa treścią wiadomości
    }

    @Test("porażka akcji trafia do dziennika systemowego także bez --verbose")
    func failuresAreLoggedWithoutVerbose() {
        let system = Captured(), verbose = Captured()
        let failure = ActionFailure(rule: "r", action: .shortcut(name: "X", input: nil), reason: "boom")

        Daemon.failureHandler(log: nil, system: { system.add($0) })(failure)
        #expect(system.items.count == 1)

        Daemon.failureHandler(log: { verbose.add($0) }, system: { system.add($0) })(failure)
        #expect(system.items.count == 2)
        #expect(verbose.items.count == 1)
    }

    // MARK: - Wyzwalacze

    private func vpnTrigger(name: String = "w", shortcut: String = "Skrot") -> Trigger {
        Trigger(
            name: name, kind: .vpn(services: [NamedRef(id: "Praca", name: "Praca")]), events: [.connected],
            defaultAction: TriggerAction(shortcut: ShortcutRef(name: shortcut)))
    }

    private func vpnActiveStub() -> StubSource {
        StubSource(id: "vpn", provides: ["vpn.*"], snapshot: ["vpn.connected": .bool(false), "vpn.active": .set([])])
    }

    @Test("wyzwalacz działa przez demona: zmiana stanu daje skrót i wpis w RunLog; źródło startuje na jego żądanie")
    func triggerFiresThroughDaemon() async throws {
        let vpn = vpnActiveStub(), runLog = RunLog()
        let trigger = vpnTrigger()
        let daemon = Daemon(
            configuration: .empty, triggers: [trigger], sources: [vpn], runner: log, runLog: runLog)
        var runs = await runLog.updates().makeAsyncIterator()

        await daemon.start()
        #expect(vpn.startCount == 1)
        vpn.send(.set("vpn.active", .set(["Praca"])))

        let run = try #require(await runs.next())
        #expect(log.entries == ["w>Skrot"])
        #expect(run.triggerID == trigger.id)
        #expect(run.event == .connected)
        #expect(run.outcome == .ok)
        #expect(await runLog.last(for: trigger.id) == run)
        await daemon.stop()
        #expect(vpn.stopCount == 1)
    }

    @Test("reguły i wyzwalacze działają obok siebie na wspólnym źródle")
    func rulesAndTriggersShareSources() async throws {
        let vpn = vpnActiveStub()
        let daemon = Daemon(
            configuration: try config(), triggers: [vpnTrigger()], sources: [vpn], runner: log, runLog: RunLog())

        await daemon.start()
        #expect(vpn.startCount == 1)
        vpn.send(.set("vpn.connected", true))
        vpn.send(.set("vpn.active", .set(["Praca"])))

        await log.wait { $0.contains("vpn-on>Wlaczono") && $0.contains("w>Skrot") }
        await daemon.stop()
        #expect(vpn.stopCount == 1)
    }

    @Test("isLocked trafia do silnika wyzwalaczy: blokada pomija wyzwalacz bez run_when_locked")
    func isLockedReachesEngine() async throws {
        let vpn = vpnActiveStub()
        var locked = vpnTrigger(name: "zablokowany", shortcut: "Nie")
        locked.runWhenLocked = false
        let daemon = Daemon(
            configuration: .empty, triggers: [locked, vpnTrigger(name: "zawsze")], sources: [vpn], runner: log,
            runLog: RunLog(), isLocked: { true })

        await daemon.start()
        vpn.send(.set("vpn.active", .set(["Praca"])))

        await log.wait { $0.contains("zawsze>Skrot") }
        #expect(log.entries == ["zawsze>Skrot"])
        await daemon.stop()
    }

    @Test("dopasowanie kalendarza z wyzwalacza trafia do CalendarSource obok ręcznych, a zdarzenie dochodzi do akcji")
    func triggerCalendarMatcherRegistered() async throws {
        let configuration = try Configuration.parse(yaml: "calendar:\n  matchers:\n    reczny: { title_contains: a }\nrules: []\n")
        let trigger = Trigger(
            name: "k", kind: .calendar(CalendarTriggerSpec(calendars: [])), events: [.started],
            defaultAction: TriggerAction(shortcut: ShortcutRef(name: "Spotkanie")))
        let provider = StubCalendarProvider()
        let seen = Captured()

        let source = Daemon.calendarSource(configuration: configuration, triggers: [trigger, vpnTrigger()]) { matchers, filter in
            matchers.forEach { seen.add($0.name) }
            return CalendarSource(provider: provider, matchers: matchers, filter: filter, debounce: .zero)
        }

        try #require(seen.items == ["reczny", "t-" + trigger.id.uuidString.lowercased()])

        let daemon = Daemon(configuration: configuration, triggers: [trigger], sources: [source], runner: log, runLog: RunLog())
        await daemon.start()
        provider.publish([CalendarEvent(
            id: "e1", title: "Spotkanie", start: Date().addingTimeInterval(-60), end: Date().addingTimeInterval(3600),
            calendar: "Praca")])
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["k>Spotkanie"])
        await daemon.stop()
    }

    @Test("replaceTriggers przed startem tylko podmienia listę, a start bierze nową")
    func replaceTriggersBeforeStart() async throws {
        let vpn = vpnActiveStub()
        let daemon = Daemon(
            configuration: .empty, triggers: [vpnTrigger(shortcut: "Stary")], sources: [vpn], runner: log, runLog: RunLog())

        await daemon.replaceTriggers([vpnTrigger(shortcut: "Nowy")])
        #expect(vpn.startCount == 0)

        await daemon.start()
        vpn.send(.set("vpn.active", .set(["Praca"])))
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>Nowy"])
        await daemon.stop()
    }

    @Test("replaceTriggers zachowuje ten sam RunLog i wykonawcę")
    func replaceTriggersKeepsRunLog() async throws {
        let vpn = vpnActiveStub(), runLog = RunLog()
        let replacement = vpnTrigger(shortcut: "Nowy")
        let daemon = Daemon(
            configuration: .empty, triggers: [vpnTrigger(shortcut: "Stary")], sources: [vpn], runner: log, runLog: runLog)
        await daemon.start()
        var runs = await runLog.updates().makeAsyncIterator()

        await daemon.replaceTriggers([replacement])
        vpn.send(.set("vpn.active", .set(["Praca"])))

        let run = try #require(await runs.next())
        #expect(run.triggerID == replacement.id)
        #expect(log.entries == ["w>Nowy"])
        await daemon.stop()
        #expect(vpn.stopCount == 1)
    }

    @Test("zdarzenie w trakcie wymiany nie odpala żadnego silnika: stary już stoi, a nowy ma je w bazie")
    func eventDuringSwapFiresNoEngine() async throws {
        let vpn = vpnActiveStub(), store = StateStore()
        let bluetooth = StubSource(id: "bluetooth", provides: ["bluetooth.*"], snapshot: ["bluetooth.addresses": .set([])])
        // Start nowego źródła wypada w środku wymiany, więc hook wstrzykuje zdarzenie dokładnie w tym oknie.
        bluetooth.onStart {
            var changes = await store.changes().makeAsyncIterator()
            vpn.send(.set("vpn.active", .set(["Praca"])))
            _ = await changes.next()
            // Przy złej kolejności stary silnik zdążyłby tu obsłużyć partię i wykonać akcję.
            for _ in 0..<200 { await Task.yield() }
        }
        let replacement = [
            vpnTrigger(shortcut: "Nowy"),
            Trigger(
                name: "b", kind: .bluetooth(devices: [NamedRef(id: "aa", name: "Mysz")]), events: [.connected],
                defaultAction: TriggerAction(shortcut: ShortcutRef(name: "B"))),
        ]
        let daemon = Daemon(
            configuration: .empty, triggers: [vpnTrigger(shortcut: "Stary")], sources: [vpn, bluetooth], runner: log,
            runLog: RunLog(), store: store)
        await daemon.start()

        await daemon.replaceTriggers(replacement)

        #expect(bluetooth.startCount == 1)
        #expect(vpn.startCount == 1)
        #expect(log.entries.isEmpty)
        // Kolejne przejście odpala już tylko nowy silnik i tylko raz.
        vpn.send(.set("vpn.active", .set([])))
        vpn.send(.set("vpn.active", .set(["Praca"])))
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>Nowy"])
        await daemon.stop()
    }

    // MARK: - Logowanie akcji

    @Test("--verbose pokazuje też akcje wyzwalaczy, bez wejścia skrótu")
    func loggingRunnerCoversExecute() async {
        let lines = Captured()
        let runner = LoggingRunner(base: log, write: { lines.add($0) })

        let outcome = await runner.execute(.shortcut(name: "S", input: "tajne"), forRule: "w")

        #expect(outcome == .success)
        #expect(log.entries == ["w>S"])
        #expect(lines.items == ["akcja [w] start: shortcut \"S\"", "akcja [w] koniec: shortcut \"S\""])
    }

    @Test("porażka akcji wyzwalacza trafia do tego samego dziennika co porażki reguł, a RunLog dostaje wynik")
    func triggerFailureIsLogged() async throws {
        let vpn = vpnActiveStub(), runLog = RunLog(), system = Captured()
        let trigger = vpnTrigger()
        let runner = Daemon.actionRunner(
            base: FailingRunner(), log: nil,
            onFailure: Daemon.failureHandler(log: nil, system: { system.add($0) }))
        let daemon = Daemon(configuration: .empty, triggers: [trigger], sources: [vpn], runner: runner, runLog: runLog)
        var runs = await runLog.updates().makeAsyncIterator()

        await daemon.start()
        vpn.send(.set("vpn.active", .set(["Praca"])))

        let run = try #require(await runs.next())
        #expect(run.outcome == .failed("boom"))
        #expect(system.items == ["BŁĄD akcji [w]: boom"])
        await daemon.stop()
    }

    @Test("przy --verbose porażka wykonania idzie też na log, między startem a końcem")
    func verboseRunnerReportsFailure() async {
        let lines = Captured(), system = Captured()
        let log: @Sendable (String) -> Void = { lines.add($0) }
        let runner = Daemon.actionRunner(
            base: FailingRunner(), log: log, onFailure: Daemon.failureHandler(log: log, system: { system.add($0) }))

        let outcome = await runner.execute(.shortcut(name: "S", input: nil), forRule: "w")

        #expect(outcome == .failure("boom"))
        #expect(system.items == ["BŁĄD akcji [w]: boom"])
        #expect(lines.items == [
            "akcja [w] start: shortcut \"S\"", "BŁĄD akcji [w]: boom", "akcja [w] koniec: shortcut \"S\"",
        ])
    }

    @Test("anulowanie przy zatrzymaniu demona nie jest porażką akcji")
    func cancellationIsNotReported() async {
        let system = Captured()
        let runner = Daemon.actionRunner(
            base: FailingRunner(), log: nil, onFailure: Daemon.failureHandler(log: nil, system: { system.add($0) }))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await runner.execute(.shortcut(name: "S", input: nil), forRule: "w")
        }

        #expect(await task.value == .failure("boom"))
        #expect(system.items.isEmpty)
    }

    @Test("porażka akcji reguły nie jest zgłaszana podwójnie: run zgłasza sam mostek")
    func ruleFailureIsNotDoubled() async {
        let system = Captured()
        let runner = Daemon.actionRunner(
            base: FailingRunner(), log: nil, onFailure: Daemon.failureHandler(log: nil, system: { system.add($0) }))

        await runner.run(.shortcut(name: "S", input: nil), forRule: "r")

        #expect(system.items.isEmpty)
    }
}

/// Wykonawca, którego każda akcja kończy się porażką.
private struct FailingRunner: ActionRunning, ActionExecuting {
    func run(_ action: ActionSpec, forRule rule: String) async {}
    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome { .failure("boom") }
}

/// Dostawca kalendarza sterowany z testu.
private final class StubCalendarProvider: CalendarEventProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [CalendarEvent] = []
    private var onChange: (@Sendable () -> Void)?

    func publish(_ events: [CalendarEvent]) {
        let notify = lock.withLock {
            current = events
            return onChange
        }
        notify?()
    }

    func accessStatus() -> CalendarAccess { .granted }
    func requestAccess() async throws {}
    func events(from: Date, to: Date) -> [CalendarEvent] { lock.withLock { current } }
    func calendars() -> [CalendarInfo] { [] }
    func start(onChange: @escaping @Sendable () -> Void) { lock.withLock { self.onChange = onChange } }
    func stop() { lock.withLock { onChange = nil } }
}

private final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var items: [String] { lock.withLock { values } }
    func add(_ value: String) { lock.withLock { values.append(value) } }
}
