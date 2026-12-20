import Foundation
import AutoMateCore

/// Minimalne źródło do testów integracji silnika z rejestrem.
final class StubSource: EventSource, @unchecked Sendable {
    let id: String
    let provides: Set<StateKey>
    let requires: Set<Permission> = []
    let debounce: Duration = .zero

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var state: [StateKey: StateValue]
    private var starts = 0
    private var stops = 0
    private var snapshots = 0
    private var startHook: (@Sendable () async -> Void)?
    private var failure: SourceError?

    init(id: String = "stub", provides: Set<StateKey>, snapshot: [StateKey: StateValue] = [:]) {
        self.id = id
        self.provides = provides
        self.state = snapshot
    }

    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    var snapshotCount: Int { lock.withLock { snapshots } }

    /// Hook wołany na początku `start`; pozwala wstrzymać start w teście współbieżności.
    func onStart(_ hook: @escaping @Sendable () async -> Void) { lock.withLock { startHook = hook } }

    func setSnapshot(_ new: [StateKey: StateValue]) { lock.withLock { state = new } }

    func send(_ update: StateUpdate) { lock.withLock { emit }?(update) }

    func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let hook = lock.withLock { startHook }
        await hook?()
        try lock.withLock {
            if let failure { throw failure }
            starts += 1
            self.emit = emit
        }
    }

    func stop() async {
        lock.withLock {
            stops += 1
            emit = nil
        }
    }

    func snapshot() async -> [StateKey: StateValue] {
        lock.withLock {
            snapshots += 1
            return state
        }
    }
}
