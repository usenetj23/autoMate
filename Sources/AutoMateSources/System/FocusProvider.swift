import Foundation
import Intents
import AutoMateCore

/// `focus.active`: czy włączony jest jakikolwiek tryb skupienia (nie jego nazwa; konkretny tryb wymaga App Intents).
/// Odczyt przez `INFocusStatusCenter` wymaga zgody „Status skupienia”. System nie ma na to powiadomienia, na które
/// można polegać, więc przy włączonym wyzwalaczu jest rzadki timer (jak w Shortery, które sprawdza co 10 s), a do
/// tego nasłuch powiadomień rozproszonych, które przyspieszają reakcję, gdy system je wyśle.
public final class SystemFocusProvider: SystemStateProviding, @unchecked Sendable {
    private static let interval: TimeInterval = 15
    private static let notifications = ["com.apple.donotdisturb.stateChanged", "com.apple.focus.stateChanged"]

    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var observers: [any NSObjectProtocol] = []
    private var last: Bool?
    private var retry: (@Sendable () -> Void)?

    public init() {}

    private static func isFocused() -> Bool { INFocusStatusCenter.default.focusStatus.isFocused ?? false }

    public func state() -> [StateKey: StateValue] { [SystemStateKeys.focusActive: .bool(Self.isFocused())] }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { retry = handler } }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        switch INFocusStatusCenter.default.authorizationStatus {
        case .authorized: break
        case .denied, .restricted: throw SourceError.denied(.focus)
        default:
            INFocusStatusCenter.default.requestAuthorization { [weak self] _ in self?.lock.withLock({ self?.retry })?() }
            throw SourceError.unavailable(L("oczekiwanie na zgodę na status skupienia"))
        }
        stop()
        lock.withLock { last = Self.isFocused() }
        let check: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let now = Self.isFocused()
            let changed = self.lock.withLock { () -> Bool in defer { self.last = now }; return self.last != now }
            if changed { onChange() }
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .seconds(5))
        timer.setEventHandler(handler: check)
        timer.resume()
        let center = DistributedNotificationCenter.default()
        let tokens = Self.notifications.map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in check() }
        }
        lock.withLock {
            self.timer = timer
            observers = tokens
        }
    }

    public func stop() {
        let (oldTimer, tokens) = lock.withLock { () -> (DispatchSourceTimer?, [any NSObjectProtocol]) in
            defer { timer = nil; observers = []; last = nil }
            return (timer, observers)
        }
        oldTimer?.cancel()
        for token in tokens { DistributedNotificationCenter.default().removeObserver(token) }
    }
}
