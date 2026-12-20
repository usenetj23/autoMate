import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakeWindowProvider: WindowProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: WindowSnapshot
    private var handler: (@Sendable () -> Void)?
    private var denied = false
    private var stops = 0

    init(_ snapshot: WindowSnapshot = WindowSnapshot(title: nil)) { self.current = snapshot }

    var stopCount: Int { lock.withLock { stops } }
    func deny() { lock.withLock { denied = true } }
    func setSnapshot(_ snapshot: WindowSnapshot) { lock.withLock { current = snapshot } }
    func trigger() { lock.withLock { handler }?() }
    func snapshot() -> WindowSnapshot { lock.withLock { current } }
    func requestAccess() throws {
        if lock.withLock({ denied }) { throw SourceError.denied(.accessibility) }
    }
    func start(onChange: @escaping @Sendable () -> Void) throws { lock.withLock { handler = onChange } }
    func stop() { lock.withLock { stops += 1; handler = nil } }
}
