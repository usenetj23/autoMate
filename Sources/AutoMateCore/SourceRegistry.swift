import Foundation

/// Zarządza cyklem życia źródeł: uruchamia je leniwie (tylko gdy ktoś zażąda ich kluczy),
/// zatrzymuje, gdy nikt już ich nie potrzebuje, i publikuje ich status w `StateStore`.
///
/// Wybudzenie z uśpienia (`NSWorkspace.didWakeNotification`) obsługuje warstwa aplikacji,
/// która woła `resync()`; rdzeń celowo nie zależy od AppKit.
public actor SourceRegistry {
    /// Dzierżawa zapotrzebowania na klucze. Zwalnia się wyłącznie własnym uchwytem, więc
    /// nadmiarowe lub powtórzone `release` jednego klienta nie odbierze referencji innemu.
    public struct Lease: Hashable, Sendable {
        fileprivate let id = UUID()
    }

    private struct Running {
        let source: any EventSource
        let input: AsyncStream<StateUpdate>.Continuation
        let pump: Task<Void, Never>
        let coalescer: Coalescer
    }

    private let store: StateStore
    private let clock: any Clock<Duration>
    private var sources: [String: any EventSource] = [:]
    private var leases: [Lease: Set<StateKey>] = [:]
    private var running: [String: Running] = [:]
    private var statuses: [String: SourceStatus] = [:]
    private var reconcileTail: Task<Void, Never>?

    public init(store: StateStore, clock: any Clock<Duration> = ContinuousClock()) {
        self.store = store
        self.clock = clock
    }

    public func register(_ source: any EventSource) async {
        precondition(sources[source.id] == nil, L("Źródło '\(source.id)' jest już zarejestrowane"))
        sources[source.id] = source
        source.setRetryHandler { [weak self] in
            Task { await self?.retryFailed() }
        }
        await perform(.reconcile)
    }

    /// Zgłasza zapotrzebowanie na klucze konkretne (od aktywnych reguł) i zwraca dzierżawę.
    @discardableResult
    public func retain(_ keys: Set<StateKey>) async -> Lease {
        let lease = Lease()
        leases[lease] = keys
        await perform(.reconcile)
        return lease
    }

    /// Cofa zapotrzebowanie z `retain`. Powtórzone zwolnienie tej samej dzierżawy jest ignorowane.
    public func release(_ lease: Lease) async {
        leases[lease] = nil
        await perform(.reconcile)
    }

    /// Zmienia klucze dzierżawy jednym uzgodnieniem: źródło żądane przed i po zmianie nie jest
    /// zatrzymywane, a nieudany start ponawiany jest raz, a nie osobno dla zwolnienia i `retain`.
    /// Dzierżawa już zwolniona zostaje zwolniona.
    public func retarget(_ lease: Lease, to keys: Set<StateKey>) async {
        // Te same klucze (zwykły zapis w GUI) to brak zmiany: nie ponawiamy startów, bo każda próba może
        // pokazać monit o zgodę. Ponowienia są w `retryFailed`.
        guard let current = leases[lease], current != keys else { return }
        leases[lease] = keys
        await perform(.reconcile)
    }

    /// Ponownie odczytuje pełny stan działających źródeł (np. po wybudzeniu z uśpienia).
    /// Idzie tym samym łańcuchem co uzgadnianie, więc nie może przeplatać się z zatrzymaniem
    /// źródła i dopisać do store kluczy, które właśnie zostały usunięte.
    public func resync() async {
        await perform(.resync)
    }

    /// Ponawia start źródeł żądanych, a niedziałających (np. po przyznaniu zgody w Ustawieniach). Woła to
    /// warstwa aplikacji przy aktywacji i otwarciu okna, a także samo źródło; bez odpytywania.
    public func retryFailed() async {
        await perform(.reconcile)
    }

    public func shutdown() async {
        leases = [:]
        await perform(.reconcile)
    }

    // MARK: - Uzgadnianie

    private enum Operation { case reconcile, resync }

    /// Serializuje operacje zmieniające cykl życia źródeł: akcje actora mogą się przeplatać
    /// na `await`, a start/stop/resync tego samego źródła nie mogą wykonywać się równolegle.
    private func perform(_ operation: Operation) async {
        let previous = reconcileTail
        let task = Task {
            await previous?.value
            switch operation {
            case .reconcile: await self.reconcileNow()
            case .resync: await self.resyncNow()
            }
        }
        reconcileTail = task
        await task.value
    }

    private func resyncNow() async {
        for (id, entry) in running.sorted(by: { $0.key < $1.key }) {
            // Partia czekająca w Coalescerze jest starsza niż migawka: bez odrzucenia nadpisałaby świeży stan po flushu.
            // `cancel()` czeka też na trwający sink; Coalescer przyjmuje potem kolejne zmiany normalnie.
            await entry.coalescer.cancel()
            await store.replace(source: id, with: await entry.source.snapshot())
        }
    }

    private func reconcileNow() async {
        let wanted = Set(sources.values.filter(isNeeded).map(\.id))
        for id in running.keys.sorted() where !wanted.contains(id) {
            await stopSource(id)
        }
        for id in wanted.sorted() where running[id] == nil {
            if let source = sources[id] { await startSource(source) }
        }
        // Źródło, które się nie uruchomiło (denied/unavailable), a którego nikt już nie żąda,
        // wraca do `idle`; inaczej status błędu wisiałby w store bez końca.
        for id in sources.keys.sorted() where !wanted.contains(id) && running[id] == nil {
            if let status = statuses[id], status != .idle { await setStatus(.idle, of: id) }
        }
    }

    private func isNeeded(_ source: any EventSource) -> Bool {
        leases.values.contains { keys in
            keys.contains { key in source.provides.contains { $0.covers(key) } }
        }
    }

    private func startSource(_ source: any EventSource) async {
        let id = source.id
        let store = self.store
        let (stream, input) = AsyncStream<StateUpdate>.makeStream()
        // maxWait: źródło emitujące częściej niż debounce (okna, szybkie przełączanie) i tak doczeka się flusha.
        let maxWait: Duration? = source.debounce > .zero ? source.debounce * 10 : nil
        let coalescer = Coalescer(delay: source.debounce, maxWait: maxWait, clock: clock) { update in
            await store.apply(update, source: id)
        }
        let pump = Task {
            for await update in stream { await coalescer.submit(update) }
        }

        do {
            try await source.start(emit: { input.yield($0) })
        } catch {
            input.finish()
            await pump.value
            await coalescer.cancel()
            await source.stop()                      // sprzątanie po częściowym starcie
            await setStatus(Self.status(for: error), of: id)
            return
        }

        running[id] = Running(source: source, input: input, pump: pump, coalescer: coalescer)
        await store.replace(source: id, with: await source.snapshot())
        await setStatus(.active, of: id)
    }

    private func stopSource(_ id: String) async {
        guard let entry = running.removeValue(forKey: id) else { return }
        // Najpierw domknij wejście i poczekaj, aż pompa przekaże wszystko, co źródło zdążyło
        // wyemitować; dopiero potem `cancel()` czeka na trwający sink. Dzięki temu żaden zapis
        // z tego źródła nie wyląduje w store po `removeAll`.
        entry.input.finish()
        await entry.pump.value
        await entry.coalescer.cancel()
        await entry.source.stop()
        await store.removeAll(ownedBy: id)
        await setStatus(.idle, of: id)
    }

    private func setStatus(_ status: SourceStatus, of id: String) async {
        statuses[id] = status
        await store.apply(.set(.sourceStatus(id), status.stateValue), source: "registry")
    }

    private static func status(for error: any Error) -> SourceStatus {
        switch error as? SourceError {
        case .denied(let permission): .denied(permission)
        case .unavailable(let reason): .unavailable(reason)
        case nil: .unavailable(String(describing: error))
        }
    }
}
