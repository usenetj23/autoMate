import Foundation
import AutoMateCore

/// Silnik reguł: obserwuje `StateStore` i uruchamia akcje przy przejściach warunków.
///
/// - `on_enter` przy przejściu false→true (po utrzymaniu przez `for:`, jeśli podano),
///   `on_exit` przy true→false. Spadek warunku w trakcie `for:` anuluje odliczanie bez żadnej akcji.
/// - Przy starcie reguła z prawdziwym warunkiem jest "aktywna" po cichu; `on_enter` odpala się
///   tylko z `run_on_start`, ale `on_exit` zadziała przy późniejszym spadku. Po `stop()`/`start()`
///   stan reguł zaczyna się od nowa. Po wybudzeniu silnik nic nie robi osobno: `resync` rejestru
///   emituje różnice jako zwykłe zmiany.
/// - Warunki są oceniane raz na partię zmian (`StateStore.batches`), więc dwa klucze zapisane razem
///   nie dają stanu pośredniego (fałszywego exit+enter).
/// - `start()`/`stop()` są szeregowane (jak `SourceRegistry.perform`): actor jest reentrant na `await`.
/// - `for:` liczy czas na `SuspendingClock`: uśpienie Maca nie skraca odliczania, więc po wybudzeniu
///   `resync` zdąży skorygować stan, zanim timer odpali na nieaktualnych danych.
public actor RuleEngine {
    private struct Runtime {
        var active = false
        var pending: Task<Void, Never>?
        var generation = 0
    }

    private let rules: [Rule]
    private let store: StateStore
    private let registry: SourceRegistry?
    private let runner: any ActionRunning
    private let clock: any Clock<Duration>

    private var state: [StateKey: StateValue] = [:]
    private var runtime: [String: Runtime] = [:]
    private var actionTails: [String: Task<Void, Never>] = [:]
    private var lease: SourceRegistry.Lease?
    private var consumer: Task<Void, Never>?
    private var running = false
    private var lifecycleTail: Task<Void, Never>?

    public init(
        rules: [Rule], store: StateStore, registry: SourceRegistry? = nil,
        runner: any ActionRunning, clock: any Clock<Duration> = SuspendingClock()
    ) {
        precondition(Set(rules.map(\.name)).count == rules.count, L("Nazwy reguł muszą być unikalne"))
        self.rules = rules
        self.store = store
        self.registry = registry
        self.runner = runner
        self.clock = clock
    }

    public func start() async { await perform(.start) }

    public func stop() async { await perform(.stop) }

    // MARK: - Cykl życia

    private enum Operation { case start, stop }

    private func perform(_ operation: Operation) async {
        let previous = lifecycleTail
        let task = Task {
            await previous?.value
            switch operation {
            case .start: await self.startNow()
            case .stop: await self.stopNow()
            }
        }
        lifecycleTail = task
        await task.value
    }

    private func startNow() async {
        guard !running else { return }
        // Dzierżawa przed subskrypcją: to, co źródła zapiszą przy starcie, trafia do migawki
        // (a nie do strumienia jako "przejście"). Migawka i strumień powstają atomowo.
        if let registry {
            lease = await registry.retain(rules.reduce(into: Set<StateKey>()) { $0.formUnion($1.keys) })
        }
        let (snapshot, batches) = await store.subscribe()
        state = snapshot
        runtime = [:]
        for rule in rules where rule.when.evaluate(state) {
            if rule.runOnStart {
                evaluate(rule)
            } else {
                runtime[rule.name, default: Runtime()].active = true
            }
        }
        running = true
        consumer = Task { [weak self] in
            for await batch in batches { await self?.handle(batch) }
        }
    }

    private func stopNow() async {
        guard running else { return }
        running = false
        consumer?.cancel()
        consumer = nil
        runtime.values.forEach { $0.pending?.cancel() }
        runtime = [:]
        actionTails.values.forEach { $0.cancel() }        // zawieszona akcja nie blokuje zatrzymania
        actionTails = [:]
        if let lease, let registry { await registry.release(lease) }
        lease = nil
    }

    // MARK: - Zmiany stanu

    private func handle(_ batch: [StateChange]) {
        guard running else { return }
        for change in batch { state[change.key] = change.new }
        let changed = Set(batch.map(\.key))
        for rule in rules where !rule.keys.isDisjoint(with: changed) { evaluate(rule) }
    }

    private func evaluate(_ rule: Rule) {
        var current = runtime[rule.name, default: Runtime()]
        defer { runtime[rule.name] = current }

        if rule.when.evaluate(state) {
            guard !current.active, current.pending == nil else { return }
            if let hold = rule.hold {
                current.generation += 1
                let clock = self.clock
                current.pending = makeTimer(on: clock, delay: hold, rule: rule.name, generation: current.generation)
            } else {
                current.active = true
                dispatch(rule.onEnter, rule: rule.name)
            }
        } else {
            current.pending?.cancel()
            current.pending = nil
            current.generation += 1
            if current.active {
                current.active = false
                dispatch(rule.onExit, rule: rule.name)
            }
        }
    }

    /// Termin liczony synchronicznie (przed utworzeniem taska), jak w `Coalescer`.
    private func makeTimer<C: Clock>(
        on clock: C, delay: Duration, rule: String, generation: Int
    ) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            await self?.holdElapsed(rule: rule, generation: generation)
        }
    }

    private func holdElapsed(rule name: String, generation: Int) {
        guard running, var current = runtime[name], current.generation == generation,
              current.pending != nil, let rule = rules.first(where: { $0.name == name })
        else { return }
        current.pending = nil
        current.active = true
        runtime[name] = current
        dispatch(rule.onEnter, rule: name)
    }

    // MARK: - Akcje

    /// Akcje jednej reguły tworzą łańcuch: enter i exit nie mogą się wyprzedzić. `stop()` anuluje
    /// łańcuch; akcja już uruchomiona w procesie kończy się sama (limit czasu pilnuje `ActionBridge`).
    private func dispatch(_ actions: [ActionSpec], rule: String) {
        guard !actions.isEmpty else { return }
        let previous = actionTails[rule]
        let runner = self.runner
        actionTails[rule] = Task {
            // `await value` nie przenosi anulowania, a `stop()` anuluje tylko ogon: bez tego wcześniejsze
            // uruchomienia z łańcucha przeżyłyby zatrzymanie.
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            for action in actions {
                if Task.isCancelled { return }
                await runner.run(action, forRule: rule)
            }
        }
    }
}
