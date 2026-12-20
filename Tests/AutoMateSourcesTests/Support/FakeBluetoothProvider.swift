import Foundation
import AutoMateCore
@testable import AutoMateSources

final class FakeBluetoothProvider: BluetoothProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: BluetoothSnapshot
    private var handler: (@Sendable () -> Void)?
    private var failure: SourceError?
    private var stops = 0
    private var paired: [BluetoothDevice] = []

    init(_ snapshot: BluetoothSnapshot = BluetoothSnapshot(connected: [])) { self.current = snapshot }

    var stopCount: Int { lock.withLock { stops } }
    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }
    func setPaired(_ devices: [BluetoothDevice]) { lock.withLock { paired = devices } }
    func pairedDevices() -> [BluetoothDevice] { lock.withLock { paired } }
    func setSnapshot(_ snapshot: BluetoothSnapshot) { lock.withLock { current = snapshot } }
    func trigger() { lock.withLock { handler }?() }
    func snapshot() -> BluetoothSnapshot { lock.withLock { current } }
    func start(onChange: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            if let failure { throw failure }
            handler = onChange
        }
    }
    func stop() { lock.withLock { stops += 1; handler = nil } }
}
