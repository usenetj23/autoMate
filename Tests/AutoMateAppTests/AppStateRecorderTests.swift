import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateApp

@Suite struct AppStateRecorderTests {
    private func temporaryStore() -> AppStateStore {
        AppStateStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("automate-recorder-\(UUID().uuidString)/state.json"))
    }

    @Test func changesAccumulateInFile() async {
        let store = temporaryStore()
        let recorder = AppStateRecorder(store: store, initial: AppState())
        let id = UUID()
        let run = TriggerRun(triggerID: id, event: .connected, detail: nil, at: Date(timeIntervalSince1970: 5), outcome: .ok)

        await recorder.setPaused(true)
        await recorder.setVerbose(true)
        await recorder.setLastRuns([id: run])

        #expect(store.load() == AppState(paused: true, verbose: true, lastRuns: [id: run]))
    }

    @Test func unchangedStateDoesNotCreateFile() async {
        let store = temporaryStore()
        let recorder = AppStateRecorder(store: store, initial: AppState(paused: true))
        await recorder.setPaused(true)
        // Plik nie powstał, więc odczyt daje stan domyślny, a nie zapisany `paused: true`.
        #expect(store.load() == AppState())
    }
}
