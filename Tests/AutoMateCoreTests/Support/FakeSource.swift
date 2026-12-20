import Foundation
@testable import AutoMateCore

/// Źródło testowe: zlicza start/stop, pozwala wstrzykiwać błędy startu i emitować zmiany.
final class FakeSource: EventSource, @unchecked Sendable {
    let id: String
    let provides: Set<StateKey>
    let requires: Set<Permission> = []
    let debounce: Duration

    private let lock = NSLock()
    private var emitter: (@Sendable (StateUpdate) -> Void)?
    private var starts = 0
    private var stops = 0
    private var failure: SourceError?
    private var currentSnapshot: [StateKey: StateValue]
    private var snapshotHook: (@Sendable () async -> Void)?

    private var attempts = 0
    private var retryHandler: (@Sendable () -> Void)?

    init(
        id: String = "fake",
        provides: Set<StateKey> = ["a.x", "a.y"],
        debounce: Duration = .zero,
        snapshot: [StateKey: StateValue] = ["a.x": 1, "a.y": 2]
    ) {
        self.id = id
        self.provides = provides
        self.debounce = debounce
        self.currentSnapshot = snapshot
    }

    var startCount: Int { lock.withLock { starts } }
    /// Wszystkie próby startu, także nieudane.
    var startAttempts: Int { lock.withLock { attempts } }
    var stopCount: Int { lock.withLock { stops } }

    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    var snapshotState: [StateKey: StateValue] {
        get { lock.withLock { currentSnapshot } }
        set { lock.withLock { currentSnapshot = newValue } }
    }

    func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { retryHandler = handler }
    }

    func requestRetry() {
        let handler = lock.withLock { retryHandler }
        handler?()
    }

    func send(_ update: StateUpdate) {
        let emit = lock.withLock { emitter }
        emit?(update)
    }

    func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        try lock.withLock {
            attempts += 1
            if let failure { throw failure }
            starts += 1
            emitter = emit
        }
    }

    func stop() async {
        lock.withLock {
            stops += 1
            emitter = nil
        }
    }

    /// Pozwala wstrzymać `snapshot()` w teście, żeby odtworzyć wyścig. Stan odczytywany
    /// jest PRZED wstrzymaniem, więc po wznowieniu zwracana jest migawka nieaktualna.
    var onSnapshot: (@Sendable () async -> Void)? {
        get { lock.withLock { snapshotHook } }
        set { lock.withLock { snapshotHook = newValue } }
    }

    func snapshot() async -> [StateKey: StateValue] {
        let state = snapshotState
        await onSnapshot?()
        return state
    }
}
