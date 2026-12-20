import Foundation
import Testing
import AutoMateCore
import AutoMateActions
import AutoMateRules
import AutoMateTriggers
@testable import AutoMateApp

@Suite("DaemonHost", .timeLimit(.minutes(1)))
struct DaemonHostTests {
    private let log = ActionLog()
    private let runLog = RunLog()
    private let vpn = StubSource(
        id: "vpn", provides: ["vpn.*"], snapshot: ["vpn.connected": .bool(false), "vpn.active": .set([])])
    private let triggerID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func yaml(_ shortcut: String) -> String {
        "rules:\n  - { name: r, when: { key: vpn.connected, is: true }, on_enter: [ { shortcut: \(shortcut) } ] }"
    }

    private func triggersYAML(_ shortcut: String) -> String {
        """
        version: 1
        triggers:
          - id: \(triggerID.uuidString)
            name: w
            type: vpn
            vpn: { services: [ { id: Praca, name: Praca } ] }
            events: [connected]
            actions: { default: { shortcut: { name: \(shortcut) } } }
        """
    }

    private let brokenConfig = "rules:\n  - { name: r, when: { key: vpn.conected, is: true }, on_enter: [ { shortcut: X } ] }"
    private let brokenTriggers = "version: 1\ntriggers: 5"

    private func makeHost() -> DaemonHost {
        let vpn = self.vpn, log = self.log, runLog = self.runLog
        return DaemonHost { configuration, triggers in
            Daemon(configuration: configuration, triggers: triggers, sources: [vpn], runner: log, runLog: runLog)
        }
    }

    private func connectRule() { vpn.send(.set("vpn.connected", true)) }
    private func connectTrigger() { vpn.send(.set("vpn.active", .set(["Praca"]))) }

    // MARK: - Ponowienie startu i statusy źródeł

    private func next(
        _ iterator: inout AsyncStream<[String: String]>.Iterator, until predicate: ([String: String]) -> Bool
    ) async -> [String: String]? {
        while let statuses = await iterator.next() {
            if predicate(statuses) { return statuses }
        }
        return nil
    }

    @Test("zgoda przyznana w trakcie pracy: ponowienie uruchamia źródło, a status dochodzi do GUI")
    func retryFailedSourcesAfterGrant() async {
        let host = makeHost()
        vpn.startError = .denied(.accessibility)
        _ = await host.start(config: yaml("A"), triggers: nil)
        var feed = await host.sourceStatuses().makeAsyncIterator()
        #expect(await next(&feed) { $0["vpn"] != nil }?["vpn"] == "denied:accessibility")

        vpn.startError = nil
        await host.retryFailedSources()

        #expect(await next(&feed) { $0["vpn"] != "denied:accessibility" }?["vpn"] == "active")
        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>A"])
        await host.stop()
    }

    @Test("statusy idą dalej po wymianie demona, a wstrzymanie je czyści")
    func statusFeedSurvivesSwapAndPause() async {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)
        var feed = await host.sourceStatuses().makeAsyncIterator()
        #expect(await next(&feed) { $0["vpn"] != nil }?["vpn"] == "active")

        vpn.startError = .denied(.bluetooth)
        _ = await host.reload(config: yaml("B"), triggers: nil)
        #expect(await next(&feed) { $0["vpn"] == "denied:bluetooth" } != nil)

        await host.setPaused(true)
        #expect(await next(&feed) { $0.isEmpty } != nil)
        vpn.startError = nil
        await host.setPaused(false)
        #expect(await next(&feed) { $0["vpn"] == "active" } != nil)
        await host.stop()
    }

    @Test("kolejna subskrypcja statusów zastępuje poprzednią i kończy jej strumień")
    func statusFeedIsReplaced() async {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)
        var first = await host.sourceStatuses().makeAsyncIterator()
        _ = await first.next()

        var second = await host.sourceStatuses().makeAsyncIterator()

        #expect(await first.next() == nil)
        #expect(await next(&second) { $0["vpn"] != nil }?["vpn"] == "active")
        await host.stop()
    }

    // MARK: - Akcje wyzwalaczy przy wymianie

    private func waitForRun(_ updates: AsyncStream<TriggerRun>) async -> TriggerRun? {
        var iterator = updates.makeAsyncIterator()
        return await iterator.next()
    }

    @Test("zapis wyzwalaczy nie przerywa trwającego skrótu: wynik trafia do dziennika")
    func saveKeepsRunningShortcut() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        log.block("w", until: gate)
        let updates = await runLog.updates()
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))
        connectTrigger()
        await log.wait { $0.contains("w>Stary") }

        _ = await host.reload(config: nil, triggers: triggersYAML("Nowy"))
        open.finish()

        #expect(await waitForRun(updates)?.triggerID == triggerID)
        await host.stop()
    }

    @Test("pełna wymiana demona przy przeładowaniu też nie przerywa trwającego skrótu")
    func fullSwapKeepsRunningShortcut() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        log.block("w", until: gate)
        let updates = await runLog.updates()
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))
        connectTrigger()
        await log.wait { $0.contains("w>Stary") }

        _ = await host.reload(config: yaml("B"), triggers: nil)
        open.finish()

        #expect(await waitForRun(updates)?.triggerID == triggerID)
        await host.stop()
    }

    @Test("wstrzymanie przerywa trwający skrót bez wpisu w dzienniku")
    func pauseCancelsRunningShortcut() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        log.block("w", until: gate)
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))
        connectTrigger()
        await log.wait { $0.contains("w>Stary") }

        await host.setPaused(true)
        open.finish()
        await host.stop()

        #expect(await runLog.last(for: triggerID) == nil)
    }

    // MARK: - Trwająca akcja po pełnej wymianie demona

    /// Wyzwalacz w trakcie akcji, po pełnej wymianie demona (zmiana `config.yaml`).
    private func hostWithRunningActionAfterFullSwap() async -> (DaemonHost, AsyncStream<Void>.Continuation) {
        let (gate, open) = AsyncStream<Void>.makeStream()
        log.block("w", until: gate)
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))
        connectTrigger()
        await log.wait { $0.contains("w>Stary") }
        _ = await host.reload(config: yaml("B"), triggers: nil)
        return (host, open)
    }

    @Test("wstrzymanie po pełnej wymianie przerywa akcję przejętą od starego demona")
    func pauseAfterFullSwapCancelsRunningAction() async {
        let (host, open) = await hostWithRunningActionAfterFullSwap()

        await host.setPaused(true)

        await log.wait { $0.contains("w>anulowana") }
        #expect(log.entries.contains("w>anulowana"))
        open.finish()
        await log.wait { $0.contains("w>koniec") }
        await host.stop()
        #expect(await runLog.last(for: triggerID) == nil)
    }

    @Test("zakończenie po pełnej wymianie przerywa akcję przejętą od starego demona")
    func stopAfterFullSwapCancelsRunningAction() async {
        let (host, open) = await hostWithRunningActionAfterFullSwap()

        await host.stop()

        await log.wait { $0.contains("w>anulowana") }
        #expect(log.entries.contains("w>anulowana"))
        open.finish()
        await log.wait { $0.contains("w>koniec") }
        #expect(await runLog.last(for: triggerID) == nil)
    }

    @Test("akcja przejęta przez dwie pełne wymiany nadal da się przerwać")
    func runSurvivesTwoFullSwapsAndCancels() async {
        let (host, open) = await hostWithRunningActionAfterFullSwap()
        _ = await host.reload(config: yaml("C"), triggers: nil)

        await host.stop()

        await log.wait { $0.contains("w>anulowana") }
        #expect(log.entries.contains("w>anulowana"))
        open.finish()
    }

    @Test("akcja usuniętego wyzwalacza po pełnej wymianie też nie zostaje osierocona")
    func deletedTriggerRunStaysCancellableAfterFullSwap() async {
        let (host, open) = await hostWithRunningActionAfterFullSwap()
        _ = await host.reload(config: yaml("C"), triggers: "")

        await host.stop()

        await log.wait { $0.contains("w>anulowana") }
        #expect(log.entries.contains("w>anulowana"))
        open.finish()
    }

    @Test("po pełnej wymianie nowe uruchomienie wyzwalacza czeka na przejętą akcję")
    func fullSwapKeepsOrderPerTrigger() async {
        // Drugi wyzwalacz na to samo zdarzenie to bariera: po jego akcji silnik obsłużył zdarzenie.
        let yaml2 = triggersYAML("Stary") + """

              - id: 11111111-2222-3333-4444-666666666666
                name: bariera
                type: vpn
                vpn: { services: [ { id: Praca, name: Praca } ] }
                events: [connected]
                actions: { default: { shortcut: { name: B } } }
            """
        let (gate, open) = AsyncStream<Void>.makeStream()
        log.block("w", until: gate)
        let updates = await runLog.updates()
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: yaml2)
        connectTrigger()
        await log.wait { $0.contains("w>Stary") && $0.contains("bariera>B") }
        _ = await host.reload(config: yaml("B"), triggers: nil)

        connectTrigger()                                   // stan nowego demona: znów „połączono”
        await log.wait { $0.filter { $0 == "bariera>B" }.count == 2 }
        await Task.yield()
        #expect(log.entries.filter { $0 == "w>Stary" }.count == 1)
        open.finish()
        await log.wait { $0.filter { $0 == "w>Stary" }.count == 2 }

        let ours = log.entries.filter { $0.hasPrefix("w>") }
        #expect(ours == ["w>Stary", "w>koniec", "w>Stary"])
        // Starszy wynik nie może nadpisać nowszego: dwa zapisy `w` w kolejności uruchomień.
        var iterator = updates.makeAsyncIterator()
        var ats: [Date] = []
        while ats.count < 2, let run = await iterator.next() {
            if run.triggerID == triggerID { ats.append(run.at) }
        }
        #expect(ats == ats.sorted())
        await host.stop()
    }

    /// Prawdziwy proces potomny za `ActionBridge`: anulowanie po wymianie ma go zakończyć przed `exit`.
    private struct SleepingRunner: ProcessRunning {
        let events: AsyncStream<String>.Continuation
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            events.yield("start")
            defer { events.yield("koniec") }
            return try await SystemProcessRunner().run(
                ProcessRequest(executable: "/bin/sleep", arguments: ["90"], timeout: .seconds(90)))
        }
    }

    @Test("zakończenie po pełnej wymianie kończy proces potomny skrótu")
    func stopAfterFullSwapTerminatesChildProcess() async {
        let (events, input) = AsyncStream<String>.makeStream()
        let vpn = self.vpn, runLog = self.runLog
        let bridge = ActionBridge(process: SleepingRunner(events: input))
        let host = DaemonHost { configuration, triggers in
            Daemon(configuration: configuration, triggers: triggers, sources: [vpn], runner: bridge, runLog: runLog)
        }
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))
        var iterator = events.makeAsyncIterator()
        connectTrigger()
        #expect(await iterator.next() == "start")
        _ = await host.reload(config: yaml("B"), triggers: nil)

        await host.stop()

        #expect(await iterator.next() == "koniec")
        #expect(await runLog.last(for: triggerID) == nil)
    }

    // MARK: - Przeładowanie

    @Test("reload podmienia reguły: stary demon zatrzymany, nowy działa")
    func reloadSwapsRules() async throws {
        let host = makeHost()
        let started = await host.start(config: yaml("Stara"), triggers: nil)
        #expect(started.configError == nil)
        #expect(started.triggersError == nil)

        let reloaded = await host.reload(config: yaml("Nowa"), triggers: nil)
        #expect(reloaded.configError == nil)
        connectRule()
        await log.wait { !$0.isEmpty }

        #expect(log.entries == ["r>Nowa"])
        #expect(vpn.startCount == 2)
        #expect(vpn.stopCount == 1)
        await host.stop()
    }

    @Test("reload podmienia wyzwalacze niezależnie od config.yaml")
    func reloadSwapsTriggers() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("Stary"))

        let reloaded = await host.reload(config: nil, triggers: triggersYAML("Nowy"))

        #expect(reloaded.triggersError == nil)
        connectTrigger()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>Nowy"])
        await host.stop()
    }

    @Test("błędny YAML zwraca błąd, a działająca konfiguracja zostaje nietknięta")
    func invalidReloadKeepsRunning() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("Stara"), triggers: nil)

        let report = await host.reload(config: brokenConfig, triggers: nil)

        #expect(report.configError != nil)
        #expect(vpn.stopCount == 0)
        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>Stara"])
        await host.stop()
    }

    @Test("ten sam tekst nie restartuje demona (watcher plików bywa wielokrotny)")
    func identicalReloadIsNoOp() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        let report = await host.reload(config: yaml("A"), triggers: triggersYAML("T"))

        #expect(report.configError == nil)
        #expect(report.triggersError == nil)
        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        await host.stop()
    }

    @Test("brak pliku wyzwalaczy i pusty plik to to samo: bez restartu")
    func missingAndEmptyTriggersAreEqual() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)

        let report = await host.reload(config: nil, triggers: "")

        #expect(report.triggersError == nil)
        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        await host.stop()
    }

    @Test("usunięcie pliku wyzwalaczy (pusty tekst) wyłącza wyzwalacze")
    func emptyTriggersRemoveTriggers() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        _ = await host.reload(config: nil, triggers: "")

        #expect(await host.triggers().isEmpty)
        connectTrigger()
        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>A"])
        await host.stop()
    }

    @Test("równoległe przeładowania są szeregowane: źródło startuje i staje w parach")
    func concurrentReloadsAreSerialized() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)

        await withTaskGroup(of: Void.self) { group in
            for name in ["B", "C", "D", "E"] {
                group.addTask { _ = await host.reload(config: self.yaml(name), triggers: nil) }
            }
        }

        // Dokładnie jeden demon działa: startów o jeden więcej niż stopów.
        #expect(vpn.startCount == vpn.stopCount + 1)
        await host.stop()
        #expect(vpn.startCount == vpn.stopCount)
    }

    @Test("start z błędnym YAML zgłasza błąd i niczego nie uruchamia")
    func invalidStart() async {
        let host = makeHost()
        let report = await host.start(config: "rules: 5", triggers: nil)
        #expect(report.configError != nil)
        #expect(vpn.startCount == 0)
        await host.stop()
    }

    // MARK: - Niezależność plików

    @Test("brak pliku wyzwalaczy: reguły działają i nie ma błędu")
    func missingTriggersFile() async throws {
        let host = makeHost()

        let report = await host.start(config: yaml("A"), triggers: nil)

        #expect(report.configError == nil)
        #expect(report.triggersError == nil)
        #expect(await host.triggers().isEmpty)
        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>A"])
        await host.stop()
    }

    @Test("zepsute wyzwalacze przy starcie: błąd w raporcie, reguła z config działa")
    func brokenTriggersAtStartKeepRules() async throws {
        let host = makeHost()

        let report = await host.start(config: yaml("A"), triggers: brokenTriggers)

        #expect(report.triggersError != nil)
        #expect(report.configError == nil)
        #expect(await host.triggers().isEmpty)
        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>A"])
        await host.stop()
    }

    @Test("zepsute wyzwalacze przy przeładowaniu: poprzedni wyzwalacz działa, a reguła też")
    func brokenTriggersOnReloadKeepPrevious() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        let report = await host.reload(config: nil, triggers: brokenTriggers)

        #expect(report.triggersError != nil)
        #expect(report.configError == nil)
        #expect(vpn.stopCount == 0)
        #expect(await host.triggers().map(\.id) == [triggerID])
        connectTrigger()
        connectRule()
        await log.wait { $0.count == 2 }
        #expect(Set(log.entries) == ["w>T", "r>A"])
        await host.stop()
    }

    @Test("zepsuty config przy starcie: błąd w raporcie, wyzwalacz działa")
    func brokenConfigAtStartKeepsTriggers() async throws {
        let host = makeHost()

        let report = await host.start(config: brokenConfig, triggers: triggersYAML("T"))

        #expect(report.configError != nil)
        #expect(report.triggersError == nil)
        connectTrigger()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>T"])
        await host.stop()
    }

    @Test("zepsuty config przy przeładowaniu: poprzednia reguła i wyzwalacz działają")
    func brokenConfigOnReloadKeepsPrevious() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        let report = await host.reload(config: brokenConfig, triggers: nil)

        #expect(report.configError != nil)
        #expect(report.triggersError == nil)
        #expect(vpn.stopCount == 0)
        connectTrigger()
        connectRule()
        await log.wait { $0.count == 2 }
        #expect(Set(log.entries) == ["w>T", "r>A"])
        await host.stop()
    }

    @Test("jeden plik zepsuty, drugi poprawny w tym samym przeładowaniu: poprawny wchodzi")
    func goodFileAppliesWhenOtherIsBroken() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        let report = await host.reload(config: brokenConfig, triggers: triggersYAML("Nowy"))

        #expect(report.configError != nil)
        #expect(report.triggersError == nil)
        connectTrigger()
        connectRule()
        await log.wait { $0.count == 2 }
        #expect(Set(log.entries) == ["w>Nowy", "r>A"])
        await host.stop()
    }

    @Test("naprawienie pliku zepsutego przy starcie go włącza")
    func fixingBrokenFileApplies() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: brokenTriggers)

        let report = await host.reload(config: nil, triggers: triggersYAML("T"))

        #expect(report.triggersError == nil)
        #expect(await host.triggers().map(\.id) == [triggerID])
        connectTrigger()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>T"])
        await host.stop()
    }

    // MARK: - Wstrzymanie

    @Test("wstrzymanie zatrzymuje źródła, wznowienie uruchamia je ponownie; powtórzenia nic nie zmieniają")
    func pauseStopsSourcesAndResumeRestarts() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)
        #expect(vpn.startCount == 1)

        await host.setPaused(true)
        await host.setPaused(true)
        #expect(vpn.stopCount == 1)
        #expect(vpn.startCount == 1)

        await host.setPaused(false)
        await host.setPaused(false)
        #expect(vpn.startCount == 2)
        #expect(vpn.stopCount == 1)

        connectRule()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["r>A"])
        await host.stop()
        #expect(vpn.stopCount == 2)
    }

    @Test("przeładowania podczas wstrzymania tylko zapamiętują; wznowienie bierze ostatnie dobre wersje")
    func reloadWhilePausedOnlyRemembers() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))
        await host.setPaused(true)

        #expect(await host.reload(config: yaml("Nowa"), triggers: triggersYAML("Nowy")).configError == nil)
        let broken = await host.reload(config: brokenConfig, triggers: brokenTriggers)
        #expect(broken.configError != nil)
        #expect(broken.triggersError != nil)
        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 1)

        await host.setPaused(false)
        #expect(vpn.startCount == 2)
        connectRule()
        connectTrigger()
        await log.wait { $0.count == 2 }
        #expect(Set(log.entries) == ["r>Nowa", "w>Nowy"])
        await host.stop()
    }

    @Test("start przy wstrzymaniu tylko zapamiętuje konfigurację")
    func startWhilePaused() async throws {
        let host = makeHost()
        await host.setPaused(true)

        let report = await host.start(config: yaml("A"), triggers: triggersYAML("T"))

        #expect(report.configError == nil)
        #expect(vpn.startCount == 0)
        #expect(await host.triggers().map(\.id) == [triggerID])

        await host.setPaused(false)
        #expect(vpn.startCount == 1)
        await host.stop()
    }

    @Test("wznowienie przed startem niczego nie uruchamia")
    func resumeBeforeStart() async {
        let host = makeHost()
        await host.setPaused(false)
        #expect(vpn.startCount == 0)
    }

    @Test("resync przy wstrzymaniu nie czyta źródeł; działa przed wstrzymaniem i po wznowieniu")
    func resyncWhilePaused() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)
        let before = vpn.snapshotCount
        await host.resync()
        #expect(vpn.snapshotCount == before + 1)

        await host.setPaused(true)
        let paused = vpn.snapshotCount
        await host.resync()
        #expect(vpn.snapshotCount == paused)
        #expect(vpn.startCount == 1)

        await host.setPaused(false)
        let resumed = vpn.snapshotCount
        await host.resync()
        #expect(vpn.snapshotCount == resumed + 1)
        await host.stop()
    }

    @Test("stop wygrywa: po nim ani reload, ani wznowienie nie uruchamiają demona")
    func stopWins() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)
        await host.setPaused(true)
        await host.stop()
        #expect(vpn.stopCount == 1)

        _ = await host.reload(config: yaml("B"), triggers: nil)
        await host.setPaused(false)

        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 1)
    }

    @Test("operacje wysłane razem ze stop są szeregowane: w dowolnej kolejności nic nie działa po zatrzymaniu")
    func concurrentPauseAndStopAreSerialized() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: nil)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await host.setPaused(true) }
            group.addTask { await host.setPaused(false) }
            group.addTask { _ = await host.reload(config: self.yaml("B"), triggers: nil) }
            group.addTask { await host.stop() }
            group.addTask { await host.setPaused(true) }
            group.addTask { await host.setPaused(false) }
        }
        #expect(vpn.startCount == vpn.stopCount)

        let starts = vpn.startCount
        await host.setPaused(false)
        #expect(vpn.startCount == starts)
    }

    // MARK: - Wymiana samych wyzwalaczy

    private func trigger(id: String, name: String, shortcut: String) -> String {
        """
          - id: \(id)
            name: \(name)
            type: vpn
            vpn: { services: [ { id: Praca, name: Praca } ] }
            events: [connected]
            actions: { default: { shortcut: { name: \(shortcut) } } }

        """
    }

    private func calendarTrigger(id: String, name: String, title: String, shortcut: String = "K") -> String {
        """
          - id: \(id)
            name: \(name)
            type: calendar
            calendar: { calendars: [], title: { mode: contains, value: \(title) } }
            events: [started]
            actions: { default: { shortcut: { name: \(shortcut) } } }

        """
    }

    private func file(_ triggers: String...) -> String { "version: 1\ntriggers:\n" + triggers.joined() }

    private let idA = "AAAAAAAA-0000-0000-0000-000000000001"
    private let idB = "BBBBBBBB-0000-0000-0000-000000000002"

    @Test("przeładowanie samych wyzwalaczy nie rusza reguł: run_on_start nie odpala ponownie, on_exit działa")
    func triggersOnlyReloadKeepsRules() async throws {
        vpn.setSnapshot(["vpn.connected": .bool(true), "vpn.active": .set([])])
        let host = makeHost()
        let rule = """
        rules:
          - name: r
            when: { key: vpn.connected, is: true }
            run_on_start: true
            on_enter: [ { shortcut: Wejscie } ]
            on_exit: [ { shortcut: Wyjscie } ]
        """
        _ = await host.start(config: rule, triggers: file(trigger(id: idA, name: "stary", shortcut: "S")))
        await log.wait { $0 == ["r>Wejscie"] }

        let report = await host.reload(config: nil, triggers: file(trigger(id: idB, name: "nowy", shortcut: "N")))

        #expect(report.triggersError == nil)
        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        connectTrigger()
        await log.wait { $0.contains("nowy>N") }
        vpn.send(.set("vpn.connected", false))
        await log.wait { $0.contains("r>Wyjscie") }
        #expect(log.entries.sorted() == ["nowy>N", "r>Wejscie", "r>Wyjscie"])
        #expect(await runLog.last(for: UUID(uuidString: idA)!) == nil)
        await host.stop()
        #expect(vpn.stopCount == 1)
    }

    @Test("źródło żądane tylko przez wyzwalacze nie restartuje się przy wymianie, a zdarzenie odpala raz")
    func triggerSwapKeepsSharedSourceAndFiresOnce() async throws {
        let host = makeHost()
        _ = await host.start(config: "rules: []", triggers: file(trigger(id: idA, name: "w", shortcut: "Stary")))
        #expect(vpn.startCount == 1)

        _ = await host.reload(config: nil, triggers: file(trigger(id: idA, name: "w", shortcut: "Nowy")))

        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        connectTrigger()
        await log.wait { !$0.isEmpty }
        vpn.send(.set("vpn.active", .set([])))
        connectTrigger()
        await log.wait { $0.count >= 2 }
        #expect(log.entries == ["w>Nowy", "w>Nowy"])
        await host.stop()
        #expect(vpn.stopCount == 1)
    }

    @Test("wymiana wyzwalaczy przenosi zapotrzebowanie: nieużywane źródło staje, nowe startuje, nic nie wycieka")
    func triggerSwapMovesDemand() async throws {
        let bluetooth = StubSource(id: "bluetooth", provides: ["bluetooth.*"], snapshot: ["bluetooth.addresses": .set([])])
        let vpn = self.vpn, log = self.log, runLog = self.runLog
        let host = DaemonHost { configuration, triggers in
            Daemon(configuration: configuration, triggers: triggers, sources: [vpn, bluetooth], runner: log, runLog: runLog)
        }
        _ = await host.start(config: "rules: []", triggers: file(trigger(id: idA, name: "w", shortcut: "S")))
        #expect(vpn.startCount == 1)
        #expect(bluetooth.startCount == 0)

        _ = await host.reload(config: nil, triggers: """
        version: 1
        triggers:
          - id: \(idB)
            name: b
            type: bluetooth
            bluetooth: { devices: [ { id: aa, name: Mysz } ] }
            events: [connected]
            actions: { default: { shortcut: { name: B } } }
        """)
        #expect(vpn.stopCount == 1)
        #expect(bluetooth.startCount == 1)
        bluetooth.send(.set("bluetooth.addresses", .set(["aa"])))
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["b>B"])

        _ = await host.reload(config: nil, triggers: "")
        #expect(bluetooth.stopCount == 1)
        #expect(vpn.startCount == 1)
        await host.stop()
    }

    @Test("zmiana dopasowania kalendarza wymienia całego demona (CalendarSource ma stałą listę)")
    func calendarMatcherChangeSwapsFully() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: file(calendarTrigger(id: idA, name: "k", title: "X")))
        #expect(vpn.startCount == 1)

        _ = await host.reload(config: nil, triggers: file(calendarTrigger(id: idA, name: "k", title: "Y")))

        #expect(vpn.startCount == 2)
        #expect(vpn.stopCount == 1)
        await host.stop()
    }

    private func timeTrigger(id: String, name: String, hour: Int, shortcut: String = "K") -> String {
        """
          - id: \(id)
            name: \(name)
            type: time
            time: { unit: daily, hour: \(hour) }
            events: [day]
            actions: { default: { shortcut: { name: \(shortcut) } } }

        """
    }

    @Test("zmiana harmonogramu czasu wymienia całego demona (TimeSource ma stałą listę)")
    func timeScheduleChangeSwapsFully() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: file(timeTrigger(id: idA, name: "t", hour: 8)))
        #expect(vpn.startCount == 1)

        _ = await host.reload(config: nil, triggers: file(timeTrigger(id: idA, name: "t", hour: 9)))

        #expect(vpn.startCount == 2)
        #expect(vpn.stopCount == 1)
        await host.stop()
    }

    @Test("ten sam harmonogram czasu (inna akcja): reguły nietknięte")
    func unchangedTimeScheduleKeepsRules() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: file(timeTrigger(id: idA, name: "t", hour: 8, shortcut: "K1")))

        _ = await host.reload(config: nil, triggers: file(timeTrigger(id: idA, name: "t", hour: 8, shortcut: "K2")))

        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        await host.stop()
    }

    private func staticTrigger(id: String, name: String, type: String, section: String, events: String, shortcut: String = "K") -> String {
        """
          - id: \(id)
            name: \(name)
            type: \(type)
            \(type): \(section)
            events: [\(events)]
            actions: { default: { shortcut: { name: \(shortcut) } } }

        """
    }

    @Test("zmiana folderu, skrótu klawiszowego i słońca wymienia całego demona; sama akcja nie")
    func staticSourceChangesSwapFully() async throws {
        let cases: [(String, String, String, String, String)] = [
            ("folder", "{path: \"/tmp/a\"}", "{path: \"/tmp/b\"}", "added", "folder"),
            ("hotkey", "{key_code: 40, modifiers: 1, label: \"⌘K\"}", "{key_code: 41, modifiers: 1, label: \"⌘L\"}", "pressed", "hotkey"),
            ("sun", "{event: sunset, offset: 0m}", "{event: sunset, offset: 30m}", "sunset", "sun"),
            ("mouse", "{button: 2, modifiers: 0}", "{button: 2, modifiers: 4}", "clicked", "mouse"),
            ("idle", "{threshold: 10m}", "{threshold: 20m}", "idle", "idle"),
        ]
        for (type, before, after, event, name) in cases {
            let host = makeHost()
            let starts = vpn.startCount
            _ = await host.start(config: yaml("A"), triggers: file(staticTrigger(id: idA, name: name, type: type, section: before, events: event)))
            _ = await host.reload(config: nil, triggers: file(staticTrigger(id: idA, name: name, type: type, section: before, events: event, shortcut: "Inny")))
            #expect(vpn.startCount == starts + 1, "\(type): sama akcja nie wymienia demona")
            _ = await host.reload(config: nil, triggers: file(staticTrigger(id: idA, name: name, type: type, section: after, events: event)))
            #expect(vpn.startCount == starts + 2, "\(type): zmiana źródła wymienia demona")
            await host.stop()
        }
    }

    @Test("usunięcie wyzwalacza kalendarza także wymienia całego demona")
    func calendarMatcherRemovalSwapsFully() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: file(calendarTrigger(id: idA, name: "k", title: "X")))

        _ = await host.reload(config: nil, triggers: "")

        #expect(vpn.startCount == 2)
        await host.stop()
    }

    @Test("te same dopasowania kalendarza (inna akcja, inna kolejność): reguły nietknięte")
    func unchangedCalendarMatchersKeepRules() async throws {
        let host = makeHost()
        let first = calendarTrigger(id: idA, name: "a", title: "X", shortcut: "K1")
        let second = calendarTrigger(id: idB, name: "b", title: "Y", shortcut: "K2")
        _ = await host.start(config: yaml("A"), triggers: file(first, second))

        _ = await host.reload(config: nil, triggers: file(second, calendarTrigger(id: idA, name: "a", title: "X", shortcut: "K3")))

        #expect(vpn.startCount == 1)
        #expect(vpn.stopCount == 0)
        await host.stop()
    }

    @Test("wymiana samych wyzwalaczy przy wstrzymaniu tylko zapamiętuje; wznowienie bierze nowe")
    func triggersOnlyReloadWhilePaused() async throws {
        let host = makeHost()
        _ = await host.start(config: "rules: []", triggers: file(trigger(id: idA, name: "w", shortcut: "Stary")))
        await host.setPaused(true)

        _ = await host.reload(config: nil, triggers: file(trigger(id: idA, name: "w", shortcut: "Nowy")))
        #expect(vpn.startCount == 1)

        await host.setPaused(false)
        #expect(vpn.startCount == 2)
        connectTrigger()
        await log.wait { !$0.isEmpty }
        #expect(log.entries == ["w>Nowy"])
        await host.stop()
    }

    // MARK: - Stan

    @Test("triggers() zwraca ostatnie poprawne wyzwalacze")
    func lastGoodTriggers() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))
        #expect(await host.triggers().first?.defaultAction?.shortcut?.name == "T")

        _ = await host.reload(config: nil, triggers: brokenTriggers)
        #expect(await host.triggers().first?.defaultAction?.shortcut?.name == "T")

        _ = await host.reload(config: nil, triggers: triggersYAML("U"))
        #expect(await host.triggers().first?.defaultAction?.shortcut?.name == "U")
        await host.stop()
    }

    @Test("RunLog przeżywa przeładowanie i wstrzymanie")
    func runLogSurvivesReloadAndPause() async throws {
        let host = makeHost()
        _ = await host.start(config: yaml("A"), triggers: triggersYAML("T"))
        var runs = await runLog.updates().makeAsyncIterator()
        connectTrigger()
        let run = try #require(await runs.next())

        _ = await host.reload(config: yaml("B"), triggers: nil)
        await host.setPaused(true)
        await host.setPaused(false)

        #expect(await runLog.last(for: triggerID) == run)
        await host.stop()
    }

    @Test("prepare jest wołane na każdym nowym demonie, także po wznowieniu")
    func prepareRunsForEveryDaemon() async throws {
        let prepared = Counter()
        let vpn = self.vpn, log = self.log, runLog = self.runLog
        let host = DaemonHost(prepare: { _ in prepared.increment() }) { configuration, triggers in
            Daemon(configuration: configuration, triggers: triggers, sources: [vpn], runner: log, runLog: runLog)
        }
        _ = await host.start(config: yaml("A"), triggers: nil)
        _ = await host.reload(config: yaml("B"), triggers: nil)
        await host.setPaused(true)
        await host.setPaused(false)

        #expect(prepared.value == 3)
        await host.stop()
    }
    // MARK: - Odczyt pliku w kolejce hosta

    @Test("reload(reading:) czyta plik dopiero w swojej kolejce, więc nie cofa nowszego zapisu")
    func readingHappensInsideChain() async {
        let gate = Gate()
        let vpn = self.vpn, log = self.log, runLog = self.runLog
        let host = DaemonHost(prepare: { _ in await gate.wait() }) { configuration, triggers in
            Daemon(configuration: configuration, triggers: triggers, sources: [vpn], runner: log, runLog: runLog)
        }
        let file = Box(triggersYAML("Stara"))
        let starting = Task { await host.start(config: yaml("R"), triggers: nil) }
        await gate.waitUntilEntered()               // start stoi w łańcuchu operacji

        // Obserwator: zdarzenie sprzed zapisu. Zapis z GUI zmienia plik, zanim odczyt dojdzie do kolejki.
        let reloading = Task { await host.reload(reading: { (config: nil, triggers: FileRead(text: file.value)) }) }
        for _ in 0..<50 { await Task.yield() }
        file.value = triggersYAML("Nowa")

        gate.open()
        _ = await starting.value
        _ = await reloading.value
        #expect(await host.triggers().first?.defaultAction?.shortcut?.name == "Nowa")
        await host.stop()
    }

    @Test("reload(reading:) dokleja błąd odczytu do raportu i zostawia działającą wersję")
    func readingErrorGoesToReport() async {
        let host = makeHost()
        _ = await host.start(config: yaml("R"), triggers: triggersYAML("Skrót"))
        let report = await host.reload(reading: {
            (config: FileRead(error: "plik 666"), triggers: FileRead(error: "plik 777"))
        })
        #expect(report.configError == "plik 666")
        #expect(report.triggersError == "plik 777")
        #expect(await host.triggers().count == 1)
        #expect(await host.ruleNames() == ["r"])
        await host.stop()
    }

    @Test("reload(reading:) z poprawnym tekstem działa jak zwykły reload; złe YAML w raporcie")
    func readingParsesLikeReload() async {
        let host = makeHost()
        _ = await host.start(config: yaml("R"), triggers: nil)
        let good = await host.reload(reading: { (config: nil, triggers: FileRead(text: triggersYAML("S"))) })
        #expect(good.triggersError == nil)
        #expect(await host.triggers().count == 1)
        let bad = await host.reload(reading: { (config: FileRead(text: brokenConfig), triggers: nil) })
        #expect(bad.configError != nil)
        await host.stop()
    }

    // MARK: - „Uruchom teraz”

    @Test("runNow wykonuje akcje wyzwalacza na działającym demonie")
    func runNowWhileRunning() async {
        let host = makeHost()
        _ = await host.start(config: yaml("R"), triggers: triggersYAML("Skrót"))
        await host.runNow(triggerID, event: .connected, detail: "Praca")
        #expect(await runLog.last(for: triggerID)?.detail == "Praca")
        #expect(log.entries.contains { $0.contains("Skrót") })
        await host.stop()
    }

    @Test("runNow działa przy wstrzymaniu, a źródła zostają zatrzymane")
    func runNowWhilePaused() async {
        let host = makeHost()
        await host.setPaused(true)
        _ = await host.start(config: yaml("R"), triggers: triggersYAML("Skrót"))
        await host.runNow(triggerID, event: .disconnected, detail: nil)
        #expect(await runLog.last(for: triggerID)?.event == .disconnected)
        #expect(vpn.startCount == 0)
        await host.stop()
    }

    @Test("runNow po zatrzymaniu i dla nieznanego wyzwalacza nic nie robi")
    func runNowIgnored() async {
        let host = makeHost()
        _ = await host.start(config: yaml("R"), triggers: triggersYAML("Skrót"))
        await host.runNow(UUID(), event: .connected, detail: nil)
        await host.stop()
        await host.runNow(triggerID, event: .connected, detail: nil)
        #expect(await runLog.last(for: triggerID) == nil)
    }

    @Test("ruleNames podaje reguły z ostatniej poprawnej konfiguracji")
    func ruleNamesFromGoodConfig() async {
        let host = makeHost()
        _ = await host.start(config: yaml("R"), triggers: nil)
        _ = await host.reload(config: brokenConfig, triggers: nil)
        #expect(await host.ruleNames() == ["r"])
        await host.stop()
    }

    @Test("pusta konfiguracja `rules: []` jest poprawna (brak pliku w trybie GUI)")
    func emptyRulesAccepted() async {
        let host = makeHost()
        let report = await host.start(config: "rules: []", triggers: nil)
        #expect(report.configError == nil)
        #expect(await host.ruleNames().isEmpty)
        await host.stop()
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String
    init(_ value: String) { stored = value }
    var value: String {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Bramka wstrzymująca operację w łańcuchu hosta; przepuszcza wszystko po `open()`.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var entered: [CheckedContinuation<Void, Never>] = []
    private var didEnter = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let (resumeNow, toNotify): (Bool, [CheckedContinuation<Void, Never>]) = lock.withLock {
                didEnter = true
                let pending = entered
                entered = []
                if isOpen { return (true, pending) }
                waiters.append(continuation)
                return (false, pending)
            }
            toNotify.forEach { $0.resume() }
            if resumeNow { continuation.resume() }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            let ready: Bool = lock.withLock {
                if didEnter { return true }
                entered.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func open() {
        let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        pending.forEach { $0.resume() }
    }
}
