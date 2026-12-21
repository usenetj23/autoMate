import Foundation

extension DistributedNotificationCenter {
    /// Like `addObserver(forName:object:queue:using:)`, but with `.deliverImmediately`: AppKit suspends distributed notifications
    /// for an inactive app, and autoMate (menu bar app) is almost always inactive, so block observers got screen lock, appearance,
    /// focus, music and Intermezzo notifications late or coalesced. Remove the returned token with `removeObserver(_:)`.
    func addImmediateObserver(forName name: Notification.Name, using handler: @escaping @Sendable (Notification) -> Void) -> any NSObjectProtocol {
        let observer = ImmediateDistributedObserver(handler)
        addObserver(observer, selector: #selector(ImmediateDistributedObserver.receive(_:)), name: name, object: nil,
                    suspensionBehavior: .deliverImmediately)
        return observer
    }
}

/// Target of the selector-based observation; the caller keeps it alive (the center does not retain observers).
final class ImmediateDistributedObserver: NSObject, @unchecked Sendable {
    private let handler: @Sendable (Notification) -> Void

    init(_ handler: @escaping @Sendable (Notification) -> Void) { self.handler = handler }

    @objc func receive(_ notification: Notification) { handler(notification) }
}
