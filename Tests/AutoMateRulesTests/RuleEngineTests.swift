import Foundation
import Testing
import AutoMateCore
@testable import AutoMateRules

@Suite("RuleEngine", .timeLimit(.minutes(1)))
struct RuleEngineTests {
    private let log = ActionLog()
    private let store = StateStore()
    private let clock = ManualClock()

    private func rule(
        _ name: String = "r", when: Condition? = nil, hold: Duration? = nil, runOnStart: Bool = false,
        enter: [String] = ["enter"], exit: [String] = ["exit"]
    ) -> Rule {
        Rule(
            name: name, when: when ?? .compare(key: "a", op: .is, value: true), hold: hold,
            runOnStart: runOnStart,
            onEnter: enter.map { .shortcut(name: $0, input: nil) },
            onExit: exit.map { .shortcut(name: $0, input: nil) })
    }

    /// Reguła-wartownik pozwala poczekać, aż silnik przetworzy wszystkie wcześniejsze zmiany.
    private var sentinel: Rule {
        Rule(name: "~", when: .compare(key: "sentinel", op: .is, value: true),
             onEnter: [.shortcut(name: "S", input: nil)], onExit: [.shortcut(name: "S", input: nil)])
    }

    private func makeEngine(_ rules: [Rule], registry: SourceRegistry? = nil) -> RuleEngine {
        RuleEngine(rules: rules + [sentinel], store: store, registry: registry, runner: log, clock: clock)
    }

    private func set(_ key: StateKey, _ value: StateValue) async {
        await store.apply(.set(key, value), source: "test")
    }

    /// Synchronizacja: po powrocie silnik przetworzył wszystko, co zapisano wcześniej.
    private func settle(_ round: Int) async {
        await set("sentinel", .bool(round % 2 == 1))
        await log.wait { $0.filter { $0 == "~>S" }.count >= round }
    }

    private var visible: [String] { log.entries.filter { $0 != "~>S" } }

    @Test("enter przy przejściu false→true, exit przy true→false")
    func enterAndExit() async {
        let engine = makeEngine([rule()])
        await engine.start()

        await set("a", true)
        await settle(1)
        #expect(visible == ["r>enter"])

        await set("a", false)
        await settle(2)
        #expect(visible == ["r>enter", "r>exit"])
        await engine.stop()
    }

    @Test("zmiana niezwiązanej wartości nie powtarza akcji")
    func unrelatedChangesDoNothing() async {
        let engine = makeEngine([rule()])
        await engine.start()
        await set("a", true)
        await set("zupelnie.inny", 1)
        await set("a", true)                         // ta sama wartość: StateStore dedupuje
        await settle(1)
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    @Test("start z prawdziwym warunkiem: bez run_on_start nic nie odpala, ale exit zadziała później")
    func trueAtStartSilent() async {
        await set("a", true)
        let engine = makeEngine([rule()])
        await engine.start()
        await settle(1)
        #expect(visible.isEmpty)

        await set("a", false)
        await settle(2)
        #expect(visible == ["r>exit"])
        await engine.stop()
    }

    @Test("run_on_start: prawdziwy warunek przy starcie odpala enter")
    func runOnStart() async {
        await set("a", true)
        let engine = makeEngine([rule(runOnStart: true)])
        await engine.start()
        await settle(1)
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    /// `stop()` anuluje ogon łańcucha; bez przeniesienia anulowania wcześniejsza akcja przeżyłaby zatrzymanie.
    @Test("stop przerywa cały łańcuch akcji reguły, a nie tylko ogon")
    func stopCancelsWholeChain() async {
        log.hold("enter")
        let engine = makeEngine([rule()])
        await set("a", false)
        await engine.start()
        await set("a", true)
        await log.wait { $0.contains("r>enter") }
        await set("a", false)                              // exit czeka w łańcuchu za enter
        await settle(1)

        await engine.stop()

        await log.wait { $0.contains("r>enter:anulowana") }
        #expect(!log.entries.contains("r>exit"))
    }

    @Test("akcje jednej reguły wykonują się po kolei")
    func actionsInOrder() async {
        let engine = makeEngine([rule(enter: ["1", "2", "3"], exit: [])])
        await engine.start()
        await set("a", true)
        await settle(1)
        #expect(visible == ["r>1", "r>2", "r>3"])
        await engine.stop()
    }

    // MARK: - for:

    @Test("for: enter dopiero po utrzymaniu warunku przez zadany czas")
    func holdDelaysEnter() async {
        let engine = makeEngine([rule(hold: .seconds(30))])
        await engine.start()
        await set("a", true)
        await settle(1)
        clock.advance(by: .seconds(29))
        await settle(2)
        #expect(visible.isEmpty)

        clock.advance(by: .seconds(1))
        await log.wait { $0.contains("r>enter") }
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    @Test("for: warunek, który zniknął przed upływem czasu, nie odpala ani enter, ani exit")
    func holdCancelledByDrop() async {
        let engine = makeEngine([rule(hold: .seconds(30))])
        await engine.start()
        await set("a", true)
        await settle(1)
        clock.advance(by: .seconds(20))
        await set("a", false)
        await settle(2)

        clock.advance(by: .seconds(60))
        await settle(3)
        #expect(visible.isEmpty)
        await engine.stop()
    }

    @Test("for: migotanie restartuje odliczanie; stary timer nie odpala przedwcześnie")
    func holdRestartsOnFlicker() async {
        let engine = makeEngine([rule(hold: .seconds(30))])
        await engine.start()
        await set("a", true)
        await settle(1)
        clock.advance(by: .seconds(20))
        await set("a", false)
        await set("a", true)                         // nowy start odliczania od t=20
        await settle(2)

        clock.advance(by: .seconds(10))              // t=30: stary termin minął, nowy jeszcze nie
        await settle(3)
        #expect(visible.isEmpty)

        clock.advance(by: .seconds(20))              // t=50: nowy termin
        await log.wait { $0.contains("r>enter") }
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    @Test("for: po odpaleniu enter spadek warunku daje exit")
    func exitAfterHeldEnter() async {
        let engine = makeEngine([rule(hold: .seconds(5))])
        await engine.start()
        await set("a", true)
        await settle(1)
        clock.advance(by: .seconds(5))
        await log.wait { $0.contains("r>enter") }

        await set("a", false)
        await log.wait { $0.contains("r>exit") }
        #expect(visible == ["r>enter", "r>exit"])
        await engine.stop()
    }

    // MARK: - Cykl życia

    @Test("stop() anuluje oczekujący timer for:")
    func stopCancelsHold() async {
        let engine = makeEngine([rule(hold: .seconds(5))])
        await engine.start()
        await set("a", true)
        await settle(1)

        await engine.stop()
        clock.advance(by: .seconds(60))
        for _ in 0..<50 { await Task.yield() }
        #expect(visible.isEmpty)
    }

    @Test("start() żąda kluczy reguł od rejestru, stop() je zwalnia")
    func leasesKeys() async {
        let source = StubSource(provides: ["a"])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = makeEngine([rule()], registry: registry)
        #expect(source.startCount == 0)

        await engine.start()
        #expect(source.startCount == 1)

        await engine.stop()
        #expect(source.stopCount == 1)
    }

    @Test("zmiana z żądanego źródła uruchamia regułę (integracja z rejestrem)")
    func registryIntegration() async {
        let source = StubSource(provides: ["a"], snapshot: ["a": false])
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = makeEngine([rule()], registry: registry)
        await engine.start()

        source.send(.set("a", true))
        await log.wait { $0.contains("r>enter") }
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    // MARK: - Przegląd: cykl życia i partie

    @Test("stop() w trakcie start() nie zostawia dzierżawy ani głuchego silnika")
    func stopDuringStart() async {
        let source = StubSource(provides: ["a"], snapshot: ["a": false])
        let (entered, enteredIn) = AsyncStream<Void>.makeStream()
        let (gate, gateIn) = AsyncStream<Void>.makeStream()
        source.onStart {
            enteredIn.yield()
            for await _ in gate { break }
        }
        let registry = SourceRegistry(store: store)
        await registry.register(source)
        let engine = makeEngine([rule()], registry: registry)

        let starting = Task { await engine.start() }
        var wait = entered.makeAsyncIterator()
        await wait.next()                                  // start() wisi w retain -> source.start
        let stopping = Task { await engine.stop() }
        for _ in 0..<100 { await Task.yield() }
        gateIn.yield()
        await starting.value
        await stopping.value

        #expect(source.stopCount == source.startCount)     // brak wycieku dzierżawy
        #expect(source.startCount == 1)
    }

    @Test("dwa równoległe start() dają jednego konsumenta: akcja odpala się raz")
    func concurrentStartsDoNotDuplicate() async {
        let engine = makeEngine([rule()])
        async let first: Void = engine.start()
        async let second: Void = engine.start()
        _ = await (first, second)

        await set("a", true)
        await settle(1)
        #expect(visible == ["r>enter"])
        await engine.stop()
    }

    @Test("restart: aktywność reguły nie przechodzi przez stop()")
    func restartResetsRuntime() async {
        await set("a", true)
        let engine = makeEngine([rule(runOnStart: true)])
        await engine.start()
        await log.wait { $0.contains("r>enter") }
        await engine.stop()

        await set("a", false)                              // zmiana, gdy silnik stoi
        await engine.start()
        await set("a", true)
        await log.wait { $0.filter { $0 == "r>enter" }.count == 2 }
        #expect(visible == ["r>enter", "r>enter"])         // brak spóźnionego exit za przejście sprzed restartu
        await engine.stop()
    }

    @Test("kilka kluczy zapisanych naraz nie daje fałszywego exit+enter")
    func batchHidesIntermediateState() async {
        let either = Condition.any([
            .compare(key: "a", op: .is, value: true), .compare(key: "b", op: .is, value: true),
        ])
        await set("a", true)
        await set("b", false)
        let engine = makeEngine([rule(when: either, runOnStart: true)])
        await engine.start()
        await log.wait { $0.contains("r>enter") }

        await store.apply(StateUpdate(set: ["a": false, "b": true]), source: "test")   // jedna partia
        await settle(1)

        #expect(visible == ["r>enter"])                    // brak exit w trakcie przejścia
        await engine.stop()
    }

    @Test("usunięcie klucza ze store daje exit")
    func removedKeyTriggersExit() async {
        let engine = makeEngine([rule()])
        await engine.start()
        await set("a", true)
        await settle(1)

        await store.apply(.remove("a"), source: "test")
        await settle(2)

        #expect(visible == ["r>enter", "r>exit"])
        await engine.stop()
    }

    @Test("run_on_start razem z for: odpala enter dopiero po utrzymaniu")
    func runOnStartWithHold() async {
        await set("a", true)
        let engine = makeEngine([rule(hold: .seconds(10), runOnStart: true)])
        await engine.start()
        await settle(1)
        #expect(visible.isEmpty)

        clock.advance(by: .seconds(10))
        await log.wait { $0.contains("r>enter") }
        #expect(visible == ["r>enter"])
        await engine.stop()
    }
}
