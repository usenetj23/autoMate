import AutoMateTriggers
import Foundation
import os

/// Jedyny zapisujący `state.json` w działającym procesie: zmiany idą po kolei, poza głównym wątkiem.
/// Porażka zapisu nie przerywa pracy (stan w pamięci jest dalej aktualny), tylko trafia do dziennika.
public actor AppStateRecorder {
    private static let logger = Logger(subsystem: "pl.automate", category: "state")

    private let store: AppStateStore
    private var state: AppState

    public init(store: AppStateStore, initial: AppState) {
        self.store = store
        self.state = initial
    }

    public func setPaused(_ paused: Bool) { change { $0.paused = paused } }

    public func setVerbose(_ verbose: Bool) { change { $0.verbose = verbose } }

    public func setLastRuns(_ runs: [UUID: TriggerRun]) { change { $0.lastRuns = runs } }

    private func change(_ apply: (inout AppState) -> Void) {
        var updated = state
        apply(&updated)
        guard updated != state else { return }
        state = updated
        do {
            try store.save(updated)
        } catch {
            Self.logger.error("nie udało się zapisać state.json: \(String(describing: error), privacy: .public)")
        }
    }
}
