import Foundation
import AutoMateCore
import AutoMateRules
import AutoMateSources

/// Silnik wyzwalaczy: obserwuje `StateStore`, porównuje kolejne migawki przez `TriggerDetector`
/// i wykonuje akcje wyzwalaczy (skrót z wejściem tekstowym, powiadomienie).
///
/// - Start: dzierżawa kluczy włączonych wyzwalaczy → `subscribe()` → migawka jako baza (z samej bazy
///   nic nie odpala) → konsument partii. `start()`/`stop()` są szeregowane, bo actor jest reentrant na `await`.
/// - Zdarzenie jest pomijane przy blokadzie ekranu (o ile nie `runWhenLocked`) i w trakcie cooldownu
///   (klucz `"<id>|<zdarzenie>|<element>"`, więc drugi VPN nie ginie w cooldownie pierwszego; czas zapisywany
///   przy wykonaniu, nie przy pominięciu).
/// - Akcje jednego wyzwalacza tworzą łańcuch; różne wyzwalacze biegną równolegle. `stop()` anuluje
///   łańcuchy, a wyniki przerwanych uruchomień nie trafiają do `RunLog`.
/// - Wymiana silnika (zapis w GUI, przeładowanie) anuluje tylko uruchomienia oczekujące: akcja już trwająca
///   kończy się i zapisuje wynik. Następca zawsze przejmuje jej śledzenie (`Handover`, `InFlightRuns`): nowe
///   uruchomienie tego wyzwalacza czeka na jej koniec, a `stop()` następcy ją przerywa. Akcja, której nikt nie
///   śledzi, przeżyłaby wstrzymanie i zakończenie procesu.
public actor TriggerEngine {
    /// To, co następca przejmuje przy wymianie: dzierżawa (źródła się nie restartują) i niedokończone uruchomienia.
    public struct Handover: Sendable {
        fileprivate let lease: SourceRegistry.Lease?
        fileprivate let runs: InFlightRuns
    }

    /// Niedokończone uruchomienia przekazywane następcy. Wyzwalacze usunięte z pliku też tu są, dopóki ich akcja
    /// trwa: bez śledzenia nie dałoby się jej przerwać. Zakończone wpisy nigdy nie przechodzą dalej.
    public struct InFlightRuns: Sendable {
        fileprivate let byTrigger: [UUID: [Run]]

        fileprivate init(_ runs: [UUID: [Run]]) { byTrigger = TriggerEngine.unfinished(runs) }

        /// Gdy nie ma następcy: przerywa wszystko.
        public func cancel() { byTrigger.values.joined().forEach { $0.task.cancel() } }
    }

    /// Jedno uruchomienie w łańcuchu wyzwalacza. Przejście `waiting → executing` albo `waiting → abandoned`
    /// jest atomowe, więc wymiana silnika nie anuluje akcji, która właśnie ruszyła.
    fileprivate final class RunTicket: @unchecked Sendable {
        private enum Phase { case waiting, executing, abandoned, finished }
        private let lock = NSLock()
        private var phase = Phase.waiting

        func beginExecuting() -> Bool {
            lock.withLock {
                guard phase == .waiting else { return false }
                phase = .executing
                return true
            }
        }

        func abandonIfWaiting() -> Bool {
            lock.withLock {
                guard phase == .waiting else { return false }
                phase = .abandoned
                return true
            }
        }

        func finish() { lock.withLock { phase = .finished } }
        var isFinished: Bool { lock.withLock { phase == .finished } }
    }

    fileprivate struct Run: Sendable {
        let ticket: RunTicket
        let task: Task<Void, Never>
    }

    private let triggers: [Trigger]
    private let store: StateStore
    private let registry: SourceRegistry
    private let executor: any ActionExecuting
    private let runLog: RunLog
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let isLocked: @Sendable () -> Bool

    private var state: [StateKey: StateValue] = [:]
    private var lastRun: [String: Date] = [:]
    /// Od kiedy gra dźwięk (do pominięcia `stopPlaying` po krótkim dźwięku); `nil`, gdy gra od startu silnika.
    private var playingSince: Date?
    /// Niezakończone uruchomienia każdego wyzwalacza, w kolejności łańcucha.
    private var runs: [UUID: [Run]] = [:]
    /// Wyzwalacze, którym właśnie odrzucono uruchomienie za pełną kolejkę (wpis w dzienniku raz na serię).
    private var overflowing: Set<UUID> = []
    /// Najwięcej zaległych uruchomień jednego wyzwalacza; nadmiar jest odrzucany z wpisem w dzienniku.
    static let maxQueuedRuns = 50
    /// Tyle po akcji wyzwalacza schowka kopie są jeszcze pomijane: odczyt co sekundę i scalanie serii opóźniają ich wykrycie.
    static let clipboardQuietPeriod: TimeInterval = 3
    private var clipboardActionEndedAt: Date?
    private static let lastRunPruneThreshold = 512
    private var pendingHandover: Handover?
    private var lease: SourceRegistry.Lease?
    private var consumer: Task<Void, Never>?
    private var running = false
    private var lifecycleTail: Task<Void, Never>?

    public init(
        triggers: [Trigger], store: StateStore, registry: SourceRegistry, executor: any ActionExecuting,
        runLog: RunLog, clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }, isLocked: @escaping @Sendable () -> Bool = { false }
    ) {
        self.triggers = triggers
        self.store = store
        self.registry = registry
        self.executor = executor
        self.runLog = runLog
        self.clock = clock
        self.now = now
        self.isLocked = isLocked
    }

    public func start() async { await perform(.start(adopting: nil)) }

    public func stop() async { await perform(.stop(handingOver: false, cancellingRunning: true)) }

    /// Pełna wymiana demona: zwalnia dzierżawę i anuluje oczekujące uruchomienia, a trwające oddaje następcy
    /// (`adopt`), który od tej chwili za nie odpowiada.
    public func stopHandingOverRuns() async -> InFlightRuns {
        await perform(.stop(handingOver: false, cancellingRunning: false))
        defer { runs = [:] }
        return InFlightRuns(runs)
    }

    /// Przejmuje uruchomienia poprzednika; nowe uruchomienia tych wyzwalaczy ustawiają się za nimi.
    public func adopt(_ inFlight: InFlightRuns) {
        runs.merge(inFlight.byTrigger) { current, adopted in adopted + current }
    }

    /// Zatrzymuje jak `stopHandingOverRuns()`, ale zamiast zwolnić dzierżawę oddaje ją następcy
    /// (`start(adopting:)`) razem z trwającymi uruchomieniami. Dzięki temu wymiana wyzwalaczy nie zatrzymuje
    /// źródeł żądanych przez oba silniki. `nil`, gdy silnik nie działał.
    public func stopHandingOverLease() async -> Handover? {
        await perform(.stop(handingOver: true, cancellingRunning: false))
        defer { pendingHandover = nil }
        return pendingHandover
    }

    /// Start na dzierżawie poprzednika; `nil` działa jak zwykły `start()`.
    public func start(adopting handover: Handover?) async {
        await perform(.start(adopting: handover))
    }

    /// „Uruchom teraz”: bez cooldownu, blokady i opóźnienia aplikacji; nie ustawia czasu cooldownu.
    /// Działa też dla wyzwalacza wyłączonego i na zatrzymanym silniku. Czeka na zakończenie akcji.
    public func runNow(_ triggerID: UUID, event: TriggerEvent, detail: String?) async {
        guard let trigger = triggers.first(where: { $0.id == triggerID }) else { return }
        await dispatch(trigger, event: event, detail: detail)?.value
    }

    /// Dla testów: czeka na koniec wszystkich łańcuchów, także anulowanych przez `stop()`
    /// (`stop()` na nie nie czeka, ale zostawia je w `runs`).
    func idle() async {
        for run in runs.values.joined() {
            // Limit czasu testu ma go zakończyć, a nie zawiesić.
            await withTaskCancellationHandler {
                await run.task.value
            } onCancel: {
                run.task.cancel()
            }
        }
    }

    /// Dla testów: ile niezakończonych uruchomień wyzwalacza śledzi silnik.
    func trackedRuns(of id: UUID) -> Int {
        (runs[id] ?? []).filter { !$0.ticket.isFinished }.count
    }

    /// Dla testów: ile wpisów trzyma silnik, razem z zakończonymi.
    var storedRunCount: Int { runs.values.joined().count }

    // MARK: - Cykl życia

    private enum Operation {
        case start(adopting: Handover?)
        case stop(handingOver: Bool, cancellingRunning: Bool)
    }

    private func perform(_ operation: Operation) async {
        let previous = lifecycleTail
        let task = Task {
            await previous?.value
            switch operation {
            case .start(let adopted): await self.startNow(adopting: adopted)
            case .stop(let handingOver, let cancellingRunning):
                await self.stopNow(handingOver: handingOver, cancellingRunning: cancellingRunning)
            }
        }
        lifecycleTail = task
        await task.value
    }

    private func startNow(adopting handover: Handover?) async {
        guard !running else { return }
        let keys = triggers.filter(\.enabled).reduce(into: Set<StateKey>()) { $0.formUnion($1.demandedKeys) }
        if let handover { adopt(handover.runs) }
        if let adopted = handover?.lease {
            await registry.retarget(adopted, to: keys)
            lease = adopted
        } else if !keys.isEmpty {
            // Każdy `retain` ponawia nieudane starty źródeł (monity TCC), a bez kluczy nie ma po co.
            lease = await registry.retain(keys)
        }
        let (snapshot, batches) = await store.subscribe()
        state = snapshot                                  // baza: z niej samej nic nie odpala
        running = true
        consumer = Task { [weak self] in
            for await batch in batches { await self?.handle(batch) }
        }
    }

    private func stopNow(handingOver: Bool, cancellingRunning: Bool) async {
        guard running else { return }
        running = false
        consumer?.cancel()
        consumer = nil
        // Bez czekania: zawieszona akcja nie blokuje zatrzymania. Wpisy zostają w `runs`, więc kolejne
        // uruchomienie tego wyzwalacza nie wyprzedzi akcji jeszcze trwającej w procesie.
        for run in runs.values.joined() where cancellingRunning || run.ticket.abandonIfWaiting() {
            run.task.cancel()
        }
        if handingOver {
            pendingHandover = Handover(lease: lease, runs: InFlightRuns(runs))
            lease = nil
            runs = [:]
            return
        }
        if let lease { await registry.release(lease) }
        lease = nil
    }

    // MARK: - Zmiany stanu

    private func handle(_ batch: [StateChange]) {
        guard running else { return }
        let old = state
        for change in batch { state[change.key] = change.new }
        if case .bool(true)? = state[SystemStateKeys.audioPlaying], old[SystemStateKeys.audioPlaying] != .bool(true) {
            playingSince = now()
        }
        let changed = Set(batch.map(\.key))
        // Raz na partię, przed uruchomieniami: jedna kopia odpala wszystkie wyzwalacze schowka.
        let isClipboardMuted = changed.contains(ClipboardSource.countKey) && isClipboardActionRecent()
        for trigger in triggers where trigger.enabled && !trigger.demandedKeys.isDisjoint(with: changed) {
            if isClipboardMuted, case .clipboard = trigger.kind { continue }
            for fire in TriggerDetector.fires(for: trigger, old: old, new: state) {
                consider(fire, of: trigger)
            }
        }
    }

    private func consider(_ fire: TriggerFire, of trigger: Trigger) {
        if !trigger.runWhenLocked && isLocked() { return }
        let key = "\(trigger.id)|\(fire.event.rawValue)|\(fire.itemID)"
        let current = now()
        // Ujemny upływ to cofnięty zegar: cooldown uznajemy za wygasły, inaczej tłumiłby dowolnie długo.
        if trigger.cooldown > .zero, let last = lastRun[key] {
            let elapsed = current.timeIntervalSince(last)
            if elapsed >= 0, elapsed < Self.seconds(trigger.cooldown) { return }
        }
        var delay = Duration.zero
        var confirm: (@Sendable () async -> Bool)?
        switch trigger.kind {
        case .app(_, let wait):
            delay = wait
        case .audio(let minPlaying) where minPlaying > .zero:
            if fire.event == .startPlaying {
                // Dźwięk musi trwać `minPlaying` i nadal grać po upływie tego czasu (krótkie dźwięki systemowe odpadają).
                delay = minPlaying
                let store = self.store
                confirm = { await store.get(SystemStateKeys.audioPlaying) == .bool(true) }
            } else if fire.event == .stopPlaying, let since = playingSince,
                      current.timeIntervalSince(since) < Self.seconds(minPlaying) {
                return                                    // dźwięk był krótszy, więc jego start też się nie odpalił
            }
        default:
            break
        }
        // Uruchomienie z potwierdzeniem (minimalny czas dźwięku) zajmuje odczekanie dopiero, gdy potwierdzenie przejdzie: pominięty
        // krótki dźwięk nie może zablokować właściwego odtwarzania tuż po nim.
        if let check = confirm, trigger.cooldown > .zero {
            let cooldown = trigger.cooldown
            confirm = { [weak self] in
                guard await check(), let self else { return false }
                return await self.claimCooldown(key, cooldown: cooldown)
            }
        }
        let confirmed = confirm != nil
        guard dispatch(trigger, event: fire.event, detail: fire.detail, item: fire.itemLabel ?? fire.itemID, delay: delay, confirm: confirm) != nil else { return }
        if trigger.cooldown > .zero, !confirmed { lastRun[key] = current }
        pruneLastRun(now: current)
    }

    /// Skrót uruchomiony kopią często sam coś kopiuje; bez tej blokady odpalałby się w kółko (także dwa wyzwalacze na zmianę).
    private func isClipboardActionRecent() -> Bool {
        let isRunning = triggers.contains { trigger in
            guard case .clipboard = trigger.kind else { return false }
            return (runs[trigger.id] ?? []).contains { !$0.ticket.isFinished }
        }
        if isRunning { return true }
        guard let clipboardActionEndedAt else { return false }
        let elapsed = now().timeIntervalSince(clipboardActionEndedAt)
        return elapsed >= 0 && elapsed < Self.clipboardQuietPeriod
    }

    private func clipboardActionEnded() { clipboardActionEndedAt = now() }

    /// Wpisy starsze niż najdłuższe odczekanie nic już nie blokują; klucze z adresami plików nie mogą rosnąć bez końca.
    private func pruneLastRun(now current: Date) {
        guard lastRun.count > Self.lastRunPruneThreshold else { return }
        let longest = triggers.map { Self.seconds($0.cooldown) }.max() ?? 0
        lastRun = lastRun.filter { current.timeIntervalSince($0.value) < longest }
    }

    /// Zajmuje odczekanie w chwili potwierdzenia; `false`, gdy inne uruchomienie zajęło je w międzyczasie.
    private func claimCooldown(_ key: String, cooldown: Duration) -> Bool {
        let current = now()
        if let last = lastRun[key] {
            let elapsed = current.timeIntervalSince(last)
            if elapsed >= 0, elapsed < Self.seconds(cooldown) { return false }
        }
        lastRun[key] = current
        return true
    }

    // MARK: - Akcje

    /// Dokłada uruchomienie do łańcucha wyzwalacza; `nil`, gdy wyzwalacz nie ma czego wykonać.
    /// `delay` podaje tylko `consider` (opóźnienie aplikacji dotyczy zdarzeń, nie „Uruchom teraz”).
    @discardableResult
    private func dispatch(
        _ trigger: Trigger, event: TriggerEvent, detail: String?, item: String? = nil, delay wait: Duration = .zero,
        confirm: (@Sendable () async -> Bool)? = nil
    ) -> Task<Void, Never>? {
        let actions = Self.actions(of: trigger, event: event, detail: detail, item: item)
        guard !actions.isEmpty else { return nil }
        var delay: (@Sendable () async throws -> Void)?
        if wait > .zero {
            let clock = self.clock
            delay = Self.sleeper(on: clock, delay: wait)
        }
        // Także po wyzwalaczach, których już nie ma; koszt ograniczony limitem `maxQueuedRuns` na wyzwalacz.
        runs = Self.unfinished(runs)
        if (runs[trigger.id]?.count ?? 0) >= Self.maxQueuedRuns {
            if overflowing.insert(trigger.id).inserted {
                let runLog = self.runLog, at = now(), id = trigger.id
                Task { await runLog.record(TriggerRun(triggerID: id, event: event, detail: nil, at: at,
                                                      outcome: .failed(L("za dużo zaległych uruchomień; kolejne pominięto")))) }
            }
            return nil
        }
        overflowing.remove(trigger.id)
        let previous = runs[trigger.id]?.last?.task
        let ticket = RunTicket()
        let executor = self.executor, runLog = self.runLog, now = self.now
        let id = trigger.id, name = trigger.name
        let task = Task {
            defer { ticket.finish() }
            // Czeka także anulowane: zatrzymanie anuluje każde uruchomienie osobno, a trwającej akcji nie wolno
            // wyprzedzić. Anulowania nie przenosimy w górę łańcucha, bo wymiana silnika jej nie przerywa.
            await previous?.value
            if Task.isCancelled { return }
            if let delay {
                do { try await delay() } catch { return }
            }
            if let confirm, !(await confirm()) { return }
            if Task.isCancelled { return }
            guard ticket.beginExecuting() else { return }
            let at = now()
            var failure: String?
            for action in actions {
                if Task.isCancelled { return }
                if case .failure(let message) = await executor.execute(action, forRule: name), failure == nil {
                    failure = message
                }
            }
            if case .clipboard = trigger.kind { await self.clipboardActionEnded() }
            // Uruchomienie przerwane przez `stop()` nie trafia do dziennika.
            if Task.isCancelled { return }
            await runLog.record(TriggerRun(
                triggerID: id, event: event, detail: trigger.kind.recordsDetail ? detail : nil, at: at,
                outcome: failure.map { .failed($0) } ?? .ok))
        }
        runs[trigger.id, default: []].append(Run(ticket: ticket, task: task))
        return task
    }

    fileprivate static func unfinished(_ runs: [UUID: [Run]]) -> [UUID: [Run]] {
        runs.compactMapValues { list in
            let active = list.filter { !$0.ticket.isFinished }
            return active.isEmpty ? nil : active
        }
    }

    private static func actions(of trigger: Trigger, event: TriggerEvent, detail: String?, item: String?) -> [ActionSpec] {
        guard let action = trigger.action(for: event) else { return [] }
        var specs: [ActionSpec] = []
        if let shortcut = action.shortcut {
            specs.append(.shortcut(
                name: shortcut.name,
                input: TriggerInput.text(event: event, detail: detail, includeDetail: trigger.includeDetail)))
        }
        if let command = action.intermezzo { specs.append(.intermezzo(path: command)) }
        if let command = action.engf { specs.append(.engf(command: command)) }
        if let speak = action.speak {
            specs.append(.speak(
                text: TriggerInput.render(speak.text, event: event, detail: detail, trigger: trigger.name, item: item),
                voice: speak.voice, deviceUID: speak.device?.id))
        }
        if let notify = action.notify {
            specs.append(.notification(
                title: TriggerInput.render(notify.title, event: event, detail: detail, trigger: trigger.name, item: item),
                body: TriggerInput.render(notify.body, event: event, detail: detail, trigger: trigger.name, item: item)))
        }
        return specs
    }

    /// Termin liczony synchronicznie (w chwili zdarzenia), jak w `Coalescer`: `advance` zegara
    /// przed uśpieniem łańcucha nie gubi opóźnienia.
    private static func sleeper<C: Clock>(
        on clock: C, delay: Duration
    ) -> @Sendable () async throws -> Void where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return { try await clock.sleep(until: deadline, tolerance: nil) }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
