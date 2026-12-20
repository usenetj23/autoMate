import Foundation
import AutoMateCore

/// Minimalne źródło do testów integracji silnika z rejestrem.
final class StubSource: EventSource, @unchecked Sendable {
    let id = "stub"
    let provides: Set<StateKey>
    let requires: Set<Permission> = []
    let debounce: Duration = .zero

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var state: [StateKey: StateValue]
    private var starts = 0
    private var stops = 0
    private var startHook: (@Sendable () async -> Void)?

    init(provides: Set<StateKey>, snapshot: [StateKey: StateValue] = [:]) {
        self.provides = provides
        self.state = snapshot
    }

    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    /// Hook wołany na początku `start`; pozwala wstrzymać start w teście współbieżności.
    func onStart(_ hook: @escaping @Sendable () async -> Void) { lock.withLock { startHook = hook } }

    func send(_ update: StateUpdate) { lock.withLock { emit }?(update) }

    func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let hook = lock.withLock { startHook }
        await hook?()
        lock.withLock {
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

    func snapshot() async -> [StateKey: StateValue] { lock.withLock { state } }
}
