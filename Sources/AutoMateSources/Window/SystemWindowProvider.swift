import AppKit
import ApplicationServices
import AutoMateCore
import os

/// Produkcyjny dostawca oparty o Accessibility (`AXUIElement`). Przy zmianie aplikacji na wierzchu
/// zakłada `AXObserver` na jej procesie (zmiana okna i tytułu). Obserwator działa na głównym runloopie.
/// Stan zmienny tylko pod `lock`; `AXObserver` jest używany wyłącznie z głównego wątku.
public final class SystemWindowProvider: WindowProviding, @unchecked Sendable {
    private static let notifications = [
        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXTitleChangedNotification,
    ]

    /// Monit Dostępności pokazywany raz na proces: dostawca powstaje przy każdej wymianie demona, a odmowa
    /// jest ponawiana przy każdej aktywacji aplikacji.
    private static let promptShown = OSAllocatedUnfairLock(initialState: false)

    private let lock = NSLock()
    private var onChange: (@Sendable () -> Void)?
    private var activation: (any NSObjectProtocol)?
    private var observer: AXObserver?
    private var observedPID: pid_t = 0

    public init() {}

    public func requestAccess() throws {
        // Pierwsze wywołanie w procesie pokazuje systemowy monit; bez zgody źródło dostaje status denied.
        let shouldPrompt = Self.promptShown.withLock { shown in
            defer { shown = true }
            return !shown
        }
        let options = ["AXTrustedCheckOptionPrompt": shouldPrompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { throw SourceError.denied(.accessibility) }
    }

    public func snapshot() -> WindowSnapshot {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else {
            return WindowSnapshot(title: nil)
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // Zawieszona aplikacja na wierzchu nie może blokować odczytu na domyślne ~6 s przy każdej zmianie.
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window else { return WindowSnapshot(title: nil) }
        var title: CFTypeRef?
        let windowElement = window as! AXUIElement
        AXUIElementSetMessagingTimeout(windowElement, Self.messagingTimeout)    // limit nie przechodzi z elementu aplikacji
        AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &title)
        let text = (title as? String).flatMap { $0.isEmpty ? nil : $0 }
        return WindowSnapshot(title: text)
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        lock.withLock { self.onChange = onChange }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.observeFrontmost()
            self?.fire()
        }
        lock.withLock { activation = token }
        DispatchQueue.main.async { [weak self] in self?.observeFrontmost() }
    }

    public func stop() {
        let token = lock.withLock { () -> (any NSObjectProtocol)? in defer { activation = nil; onChange = nil }; return activation }
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        // Silnie: obserwator trzyma wskaźnik `self` bez retencji, więc dostawca nie może zniknąć przed jego zdjęciem.
        DispatchQueue.main.async { [self] in dropObserver() }
    }

    // MARK: -

    /// Najdłuższe czekanie na odpowiedź aplikacji przez Accessibility.
    static let messagingTimeout: Float = 0.5
    private let notifyQueue = DispatchQueue(label: "pl.automate.window.notify", qos: .utility)

    /// Powiadomienia przychodzą na głównym wątku; odczyt tytułu (AX, czeka na aplikację) idzie już poza nim.
    fileprivate func fire() {
        guard let onChange = lock.withLock({ onChange }) else { return }
        notifyQueue.async { onChange() }
    }

    private func dropObserver() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = 0
    }

    private func observeFrontmost() {
        guard lock.withLock({ onChange != nil }),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != observedPID else { return }
        dropObserver()
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<SystemWindowProvider>.fromOpaque(refcon).takeUnretainedValue().fire()
        }
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications { AXObserverAddNotification(created, element, name as CFString, refcon) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedPID = app.processIdentifier
    }
}
