import Foundation
import AutoMateCore
@testable import AutoMateSources

/// Dostawca testowy: pozwala ustawić migawkę i wywołać powiadomienie o zmianie.
final class FakeVPNProvider: VPNConnectionProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: VPNSnapshot
    private var handler: (@Sendable () -> Void)?
    private var failure: SourceError?
    private var stops = 0

    init(_ snapshot: VPNSnapshot = VPNSnapshot(services: [], primaryInterface: nil)) {
        self.current = snapshot
    }

    var stopCount: Int { lock.withLock { stops } }

    var startError: SourceError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    func setSnapshot(_ snapshot: VPNSnapshot) { lock.withLock { current = snapshot } }

    /// Symuluje callback systemu.
    func trigger() {
        let handler = lock.withLock { self.handler }
        handler?()
    }

    func snapshot() -> VPNSnapshot { lock.withLock { current } }

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            if let failure { throw failure }
            handler = onChange
        }
    }

    func stop() {
        lock.withLock {
            stops += 1
            handler = nil
        }
    }
}

extension VPNServiceStatus {
    static func make(
        _ name: String,
        kind: VPNKind = .l2tp,
        state: VPNConnectionState = .connected,
        interface: String? = nil
    ) -> VPNServiceStatus {
        VPNServiceStatus(id: "id-\(name)", name: name, kind: kind, state: state, interface: interface)
    }
}
