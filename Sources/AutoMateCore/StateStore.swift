import Foundation

/// Migawka bieżącego stanu systemu i strumień jego zmian.
/// Publikuje tylko faktyczne zmiany (dedupe) i pamięta, które źródło jest właścicielem klucza.
public actor StateStore {
    private var values: [StateKey: StateValue] = [:]
    private var owners: [StateKey: String] = [:]
    private var subscribers: [UUID: AsyncStream<StateChange>.Continuation] = [:]
    private var batchSubscribers: [UUID: AsyncStream<[StateChange]>.Continuation] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func get(_ key: StateKey) -> StateValue? { values[key] }

    public func snapshot() -> [StateKey: StateValue] { values }

    /// Strumień zmian od momentu wywołania, pojedynczo. Zakończenie iteracji wyrejestrowuje subskrybenta.
    public func changes() -> AsyncStream<StateChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<StateChange>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    /// Kończy bieżące strumienie `changes()`: zmiany już wysłane dojdą do konsumenta, a jego pętla się skończy.
    /// Kolejne `changes()` działa normalnie. Partii nie dotyka (używają ich silniki).
    public func finishChanges() {
        let finishing = subscribers.values
        subscribers = [:]
        finishing.forEach { $0.finish() }
    }

    /// Strumień partii: każde `apply`/`replace` to jedna partia (bez pustych). Konsument, który
    /// ocenia warunki na całym stanie, powinien używać partii, żeby nie widzieć stanów pośrednich
    /// między dwoma kluczami zapisanymi razem.
    public func batches() -> AsyncStream<[StateChange]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[StateChange]>.makeStream()
        batchSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeBatchSubscriber(id) }
        }
        return stream
    }

    /// Migawka i strumień partii w jednym kroku aktora: żadna zmiana nie zginie ani nie wystąpi
    /// jednocześnie w migawce i w strumieniu.
    public func subscribe() -> (snapshot: [StateKey: StateValue], batches: AsyncStream<[StateChange]>) {
        (values, batches())
    }

    public func apply(_ update: StateUpdate, source: String) {
        var batch: [StateChange] = []
        for key in update.values.keys.sorted() {
            if let change = write(key, update.values[key], source: source) { batch.append(change) }
        }
        for key in update.removed.sorted() {
            if let change = write(key, nil, source: source) { batch.append(change) }
        }
        publish(batch)
    }

    /// Zastępuje cały stan źródła podaną migawką: klucze, które źródło posiadało, a których
    /// w migawce brak, są usuwane.
    public func replace(source: String, with state: [StateKey: StateValue]) {
        var batch: [StateChange] = []
        let stale = owners.filter { $0.value == source && state[$0.key] == nil }.keys.sorted()
        for key in stale {
            if let change = write(key, nil, source: source) { batch.append(change) }
        }
        for key in state.keys.sorted() {
            if let change = write(key, state[key], source: source) { batch.append(change) }
        }
        publish(batch)
    }

    public func removeAll(ownedBy source: String) {
        replace(source: source, with: [:])
    }

    /// Zapisuje wartość; zwraca zmianę, jeśli faktycznie coś się zmieniło. Nie publikuje.
    private func write(_ key: StateKey, _ new: StateValue?, source: String) -> StateChange? {
        let old = values[key]
        guard old != new else { return nil }
        values[key] = new
        owners[key] = new == nil ? nil : source
        return StateChange(key: key, old: old, new: new, at: now(), sourceID: source)
    }

    /// Publikuje po zapisaniu całej partii, więc subskrybent zawsze widzi spójny stan.
    private func publish(_ batch: [StateChange]) {
        guard !batch.isEmpty else { return }
        for change in batch { subscribers.values.forEach { $0.yield(change) } }
        batchSubscribers.values.forEach { $0.yield(batch) }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func removeBatchSubscriber(_ id: UUID) {
        batchSubscribers[id] = nil
    }
}
