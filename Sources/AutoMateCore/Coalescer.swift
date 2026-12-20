/// Scala serię update'ów w jedną partię po okresie ciszy (debounce). Opcjonalny `maxWait` ogranicza
/// łączne opóźnienie: źródło emitujące częściej niż `delay` i tak doczeka się flusha.
///
/// Termin flusha jest wyznaczany synchronicznie w `submit`, a nie w uruchomionym później tasku,
/// dzięki czemu zachowanie jest deterministyczne także z zegarem sterowanym ręcznie.
actor Coalescer {
    private let delay: Duration
    private let maxWait: Duration?
    private let clock: any Clock<Duration>
    private let sink: @Sendable (StateUpdate) async -> Void
    private var pending = StateUpdate()
    private var generation = 0
    private var timer: Task<Void, Never>?
    private var maxTimer: Task<Void, Never>?
    /// Numer bieżącej partii; zmienia się przy każdym flushu i `cancel()`, unieważniając `maxTimer`.
    private var batch = 0
    /// Ostatnie zlecone wywołanie sinka. Kolejne sinki czekają na poprzednie, więc partie
    /// trafiają do odbiorcy w kolejności, a `cancel()` może poczekać na ostatni z nich.
    private var lastSink: Task<Void, Never>?

    init(
        delay: Duration,
        maxWait: Duration? = nil,
        clock: any Clock<Duration>,
        sink: @escaping @Sendable (StateUpdate) async -> Void
    ) {
        self.delay = delay
        self.maxWait = maxWait
        self.clock = clock
        self.sink = sink
    }

    func submit(_ update: StateUpdate) async {
        guard !update.isEmpty else { return }
        guard delay > .zero else {
            await sink(update)
            return
        }
        if pending.isEmpty, let maxWait {
            maxTimer = makeMaxTimer(on: clock, wait: maxWait, batch: batch)
        }
        pending = pending.merged(with: update)
        generation += 1
        timer?.cancel()
        timer = makeTimer(on: clock, generation: generation)
    }

    /// Odrzuca oczekujące zmiany, unieważnia timer i czeka, aż trwający sink skończy.
    /// Po powrocie nic z tego Coalescera nie trafi już do odbiorcy.
    func cancel() async {
        timer?.cancel()
        timer = nil
        maxTimer?.cancel()
        maxTimer = nil
        pending = StateUpdate()
        generation += 1
        batch += 1
        await lastSink?.value
    }

    private func makeTimer<C: Clock>(on clock: C, generation: Int) -> Task<Void, Never>
    where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            await self?.fire(generation: generation)
        }
    }

    private func makeMaxTimer<C: Clock>(on clock: C, wait: Duration, batch: Int) -> Task<Void, Never>
    where C.Duration == Duration {
        let deadline = clock.now.advanced(by: wait)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            await self?.fireMax(batch: batch)
        }
    }

    private func fireMax(batch fired: Int) async {
        guard fired == batch else { return }        // partia już poszła (debounce) albo została anulowana
        await flush()
    }

    private func fire(generation fired: Int) async {
        guard fired == generation else { return }   // timer został wyprzedzony nowszym submit/cancel
        await flush()
    }

    private func flush() async {
        let batchToSend = pending
        pending = StateUpdate()
        timer?.cancel()
        timer = nil
        maxTimer?.cancel()
        maxTimer = nil
        generation += 1
        batch += 1
        guard !batchToSend.isEmpty else { return }
        let sink = self.sink
        let previous = lastSink
        let task = Task {
            await previous?.value
            await sink(batchToSend)
        }
        lastSink = task
        await task.value
    }
}
