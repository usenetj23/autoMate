import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakeAppProvider: AppProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: AppSnapshot
    private var handler: (@Sendable () -> Void)?
    private var stops = 0

    init(_ snapshot: AppSnapshot = AppSnapshot(frontmostBundleID: nil, frontmostName: nil, running: [])) {
        self.current = snapshot
    }

    var stopCount: Int { lock.withLock { stops } }
    func setSnapshot(_ snapshot: AppSnapshot) { lock.withLock { current = snapshot } }
    func trigger() { lock.withLock { handler }?() }
    func snapshot() -> AppSnapshot { lock.withLock { current } }
    func start(onChange: @escaping @Sendable () -> Void) throws { lock.withLock { handler = onChange } }
    func stop() { lock.withLock { stops += 1; handler = nil } }
}
