import AppKit
import Foundation

/// Wybudzenie oraz zmiana zegara lub strefy: timer mógł się spóźnić albo liczyć do złego terminu.
public final class SystemTimeEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    public init() {}

    public func start(onChange: @escaping @Sendable () -> Void) {
        stop()
        let handler: @Sendable (Notification) -> Void = { _ in onChange() }
        let added: [(NotificationCenter, any NSObjectProtocol)] = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: nil, using: handler)),
            (NotificationCenter.default, NotificationCenter.default.addObserver(
                forName: .NSSystemClockDidChange, object: nil, queue: nil, using: handler)),
            (NotificationCenter.default, NotificationCenter.default.addObserver(
                forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil, using: handler)),
        ]
        lock.withLock { observers = added }
    }

    public func stop() {
        let old = lock.withLock {
            defer { observers = [] }
            return observers
        }
        for (center, observer) in old { center.removeObserver(observer) }
    }
}

/// Środowisko źródła słońca: wybudzenie i zmiana zegara, a do tego nowa pozycja (terminy zależą od lokalizacji).
public final class SystemSunEnvironment: TimeEnvironmentProviding, @unchecked Sendable {
    private let time = SystemTimeEnvironment()
    private let location: LocationService
    private let lock = NSLock()
    private var observer: UUID?

    public init(location: LocationService) { self.location = location }

    public func start(onChange: @escaping @Sendable () -> Void) {
        time.start(onChange: onChange)
        let id = location.addLocationObserver(onChange)
        lock.withLock { observer = id }
    }

    public func stop() {
        time.stop()
        let id = lock.withLock { defer { observer = nil }; return observer }
        if let id { location.removeLocationObserver(id) }
    }
}
