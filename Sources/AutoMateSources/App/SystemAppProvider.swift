import AppKit

/// Produkcyjny dostawca oparty o `NSWorkspace`: powiadomienia o aktywacji, uruchomieniu i zakończeniu aplikacji
/// oraz KVO `runningApplications`. Powiadomienia pomijają aplikacje bez ikony w Docku (sprawdzone na żywo na
/// aplikacji `LSUIElement`: KVO zadziałało przy starcie i końcu, powiadomienia wcale), a właśnie je oferuje lista
/// wyboru wyzwalacza. KVO działa na głównym runloopie, który uruchamia demon.
public final class SystemAppProvider: AppProviding, @unchecked Sendable {
    private static let names: [Notification.Name] = [
        NSWorkspace.didActivateApplicationNotification,
        NSWorkspace.didLaunchApplicationNotification,
        NSWorkspace.didTerminateApplicationNotification,
    ]

    private let lock = NSLock()
    private var observers: [any NSObjectProtocol] = []
    private var runningObservation: NSKeyValueObservation?

    public init() {}

    public func snapshot() -> AppSnapshot {
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication
        let running = Set(workspace.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier))
        let runningAll = Set(workspace.runningApplications.compactMap(\.bundleIdentifier))
        return AppSnapshot(
            frontmostBundleID: front?.bundleIdentifier, frontmostName: front?.localizedName,
            running: running, runningAll: runningAll)
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        let added = Self.names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in onChange() }
        }
        let observation = NSWorkspace.shared.observe(\.runningApplications, options: []) { _, _ in onChange() }
        lock.withLock {
            observers = added
            runningObservation = observation
        }
    }

    public func stop() {
        let (old, observation) = lock.withLock { () -> ([any NSObjectProtocol], NSKeyValueObservation?) in
            defer {
                observers = []
                runningObservation = nil
            }
            return (observers, runningObservation)
        }
        observation?.invalidate()
        let center = NSWorkspace.shared.notificationCenter
        old.forEach { center.removeObserver($0) }
    }
}
