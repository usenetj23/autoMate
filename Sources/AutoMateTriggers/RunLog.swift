import Foundation

/// Wynik ostatniego uruchomienia wyzwalacza (status w GUI; zapisywany później do JSON).
public struct TriggerRun: Sendable, Equatable, Codable {
    public enum Outcome: Sendable, Equatable, Codable {
        case ok
        case failed(String)
    }

    public let triggerID: UUID
    public let event: TriggerEvent
    public let detail: String?
    public let at: Date
    public let outcome: Outcome

    public init(triggerID: UUID, event: TriggerEvent, detail: String?, at: Date, outcome: Outcome) {
        self.triggerID = triggerID
        self.event = event
        self.detail = detail
        self.at = at
        self.outcome = outcome
    }
}

/// Dziennik uruchomień: ostatnie uruchomienie każdego wyzwalacza.
public actor RunLog {
    private var runs: [UUID: TriggerRun]
    private let onChange: (@Sendable ([UUID: TriggerRun]) -> Void)?
    private var subscribers: [UUID: AsyncStream<TriggerRun>.Continuation] = [:]

    public init(initial: [UUID: TriggerRun] = [:], onChange: (@Sendable ([UUID: TriggerRun]) -> Void)? = nil) {
        self.runs = initial
        self.onChange = onChange
    }

    public func record(_ run: TriggerRun) {
        runs[run.triggerID] = run
        onChange?(runs)
        for subscriber in subscribers.values { subscriber.yield(run) }
    }

    public func last(for id: UUID) -> TriggerRun? { runs[id] }

    public func all() -> [UUID: TriggerRun] { runs }

    /// Usuwa wpisy wyzwalaczy spoza listy; `true`, gdy coś usunięto.
    @discardableResult
    public func prune(keeping ids: Set<UUID>) -> Bool {
        let kept = runs.filter { ids.contains($0.key) }
        guard kept.count != runs.count else { return false }
        runs = kept
        onChange?(runs)
        return true
    }

    /// Strumień kolejnych zapisów (bez historii sprzed subskrypcji).
    public func updates() -> AsyncStream<TriggerRun> {
        let (stream, continuation) = AsyncStream<TriggerRun>.makeStream()
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }
}
