import AppKit
import SwiftUI

/// Panel menu: bezramkowy, ale z fokusem, żeby kliknięcie gdzie indziej (utrata fokusu) go zamykało.
private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Ikona w pasku menu i jej menu jako motywowany panel (jak w Intermezzo). Panel z drzewem SwiftUI istnieje tylko, gdy jest
/// otwarty; ikonę odświeża właściciel przy zmianie stanu: bez timerów i odpytywania.
@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    struct Actions {
        let open: () -> Void
        let about: () -> Void
        let togglePause: () -> Void
        let quit: () -> Void
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model: MainWindowModel
    private let actions: Actions
    private let chip = FloatingStatusChip()
    private var panel: MenuPanel?
    private var observers: [any NSObjectProtocol] = []
    private var confirmTask: Task<Void, Never>?

    /// Ile czekać, zanim zaparkowanie uznamy za trwałe (przejściowe przeliczenia układu paska nie liczą się).
    private static let parkingConfirmation: Duration = .seconds(1)

    init(model: MainWindowModel, actions: Actions) {
        self.model = model
        self.actions = actions
        super.init()
        // Bez `autosaveName`: nowy klucz dostawał zapamiętaną pozycję spoza paska (ikona znikała), a menedżery paska
        // identyfikują aplikację po bundle id, więc stała nazwa nic nie dawała.
        item.button?.setAccessibilityLabel("autoMate")
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        chip.onClick = { [weak self] in self?.togglePanel() }
        refreshIcon()
        observeLayout()
        reevaluateParking()
    }

    deinit {
        MainActor.assumeIsolated {
            confirmTask?.cancel()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }

    func refreshIcon() {
        let symbol = model.status.symbolName
        let toolTip = model.status.errorMessages.first ?? "autoMate"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "autoMate")
        item.button?.toolTip = toolTip
        chip.update(symbol: symbol, toolTip: toolTip)
    }

    /// Zmiana trybu w Ustawieniach.
    func chipModeChanged() { reevaluateParking() }

    // MARK: - Panel menu

    @objc private func togglePanel() {
        if panel?.isVisible == true { closePanel() } else { openPanel() }
    }

    private func openPanel() {
        let view = StatusMenuView(model: model, actions: actions, dismiss: { [weak self] in self?.closePanel() })
        let height = SurfaceHost.fittingHeight(of: view, width: StatusMenuView.width)
        let size = NSSize(width: StatusMenuView.width, height: height)
        let panel = MenuPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.closePanel() }
        panel.contentView = SurfaceHost.make(view, size: size, corner: 18)
        position(panel)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func closePanel() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentView = nil                                    // drzewo SwiftUI nie żyje po zamknięciu
    }

    func windowDidResignKey(_ notification: Notification) {
        if (notification.object as? NSPanel) === panel { closePanel() }
    }

    /// Pod ikoną w pasku, a gdy ikona jest zaparkowana, pod pływającą ikoną.
    private func position(_ panel: NSPanel) {
        let anchor: NSRect
        if chip.isVisible {
            anchor = chip.frame
        } else if let button = item.button, let window = button.window {
            anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            return
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main ?? NSScreen.screens[0]
        var frame = panel.frame
        frame.origin.x = min(max(anchor.midX - frame.width / 2, screen.frame.minX + 8), screen.frame.maxX - frame.width - 8)
        frame.origin.y = chip.isVisible
            ? max(anchor.minY - frame.height - 6, screen.frame.minY + 8)
            : screen.frame.maxY - frame.height - 6
        panel.setFrame(frame, display: true)
    }

    // MARK: - Zaparkowana ikona

    /// Zdarzeniowo, bez timera: układ paska zmienia ramkę okna przycisku albo ekrany.
    private func observeLayout() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
            NSWindow.didChangeOcclusionStateNotification, NSApplication.didChangeScreenParametersNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Tożsamość obiektu to jedyne, czego trzeba; `Notification` nie przechodzi granicy izolacji.
                let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let own = self.item.button?.window.map(ObjectIdentifier.init)
                    if sender == nil || sender == own { self.reevaluateParking() }
                }
            }
            observers.append(token)
        }
    }

    private var isParked: Bool {
        let window = item.button?.window
        let gaps = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, right.minX > left.maxX
            else { return nil }
            return CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
        }
        return MenuBarParking.isParked(
            windowFrame: window?.frame, isWindowVisible: window?.isVisible ?? false,
            screenFrames: NSScreen.screens.map(\.frame), notchGaps: gaps)
    }

    private var barIconEnabled: Bool {
        (UserDefaults.standard.object(forKey: StatusChipMode.barIconKey) as? Bool) ?? true
    }

    private func reevaluateParking() {
        confirmTask?.cancel()
        item.isVisible = barIconEnabled
        let mode = StatusChipMode(stored: UserDefaults.standard.string(forKey: StatusChipMode.defaultsKey))
        guard mode.wantsChip(parked: barIconEnabled && isParked) else { return chip.hide() }
        // Tryb „zawsze” pokazuje od razu; zaparkowanie najpierw musi się utrzymać.
        if mode == .always { return showChip() }
        confirmTask = Task { [weak self] in
            try? await Task.sleep(for: Self.parkingConfirmation)
            guard !Task.isCancelled, let self, self.barIconEnabled, self.isParked else { return }
            self.showChip()
        }
    }

    private func showChip() {
        chip.show(symbol: model.status.symbolName, toolTip: model.status.errorMessages.first ?? "autoMate")
    }
}
