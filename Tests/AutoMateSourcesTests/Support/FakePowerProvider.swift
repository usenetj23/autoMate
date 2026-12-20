import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakePowerProvider: PowerProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: PowerSnapshot
    private var handler: (@Sendable () -> Void)?
    private var failure: SourceError?
    private var stops = 0

    init(_ snapshot: PowerSnapshot = PowerSnapshot(source: .ac, isCharging: false, batteryLevel: nil, lowPowerMode: false)) {
        self.current = snapshot
    }

    var stopCount: Int { lock.withLock { stops } }
    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    func setSnapshot(_ snapshot: PowerSnapshot) { lock.withLock { current = snapshot } }
    func trigger() { lock.withLock { handler }?() }

    func snapshot() -> PowerSnapshot { lock.withLock { current } }
    func start(onChange: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            if let failure { throw failure }
            handler = onChange
        }
    }
    func stop() { lock.withLock { stops += 1; handler = nil } }
}
