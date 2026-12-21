import AppKit
import SwiftUI

/// Pływająca ikona zastępcza, pokazywana tylko gdy macOS zaparkował ikonę w pasku menu. Panel na poziomie
/// paska w kolorach motywu, przeciągalny; kliknięcie bez przesunięcia woła `onClick`. Drzewo SwiftUI istnieje tylko, gdy
/// panel jest widoczny: ukryta nie kosztuje nic.
@MainActor
final class FloatingStatusChip {
    private static let originKey = "floatingStatusChipOrigin"
    private static let side: CGFloat = 30

    private let panel: NSPanel
    private let background: ChipView
    private var symbol = ""

    var onClick: (() -> Void)?

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.side, height: Self.side)
        background = ChipView(frame: frame)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = background
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        background.onClick = { [weak self] in self?.onClick?() }
        background.onMoved = { [weak self] in self?.saveOrigin() }
    }

    func show(symbol: String, toolTip: String) {
        self.symbol = symbol
        rebuild(toolTip: toolTip)
        if !panel.isVisible {
            panel.setFrameOrigin(restoredOrigin())
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        background.subviews.forEach { $0.removeFromSuperview() }          // drzewo SwiftUI nie żyje w ukryciu
    }

    /// Bez efektu, gdy ukryta.
    func update(symbol: String, toolTip: String) {
        guard panel.isVisible else { return }
        if symbol != self.symbol {
            show(symbol: symbol, toolTip: toolTip)
        } else {
            background.toolTip = toolTip                                  // nowy komunikat przy tej samej ikonie
        }
    }

    private func rebuild(toolTip: String) {
        let icon = Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .accessibilityLabel("autoMate")
        let content = SurfaceHost.make(icon, size: NSSize(width: Self.side, height: Self.side), corner: Self.side / 2)
        background.subviews.forEach { $0.removeFromSuperview() }
        content.frame = background.bounds
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        background.toolTip = toolTip
    }

    // MARK: - Pozycja

    private func saveOrigin() {
        let origin = panel.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: Self.originKey)
    }

    /// Zapamiętana pozycja, o ile jeszcze leży na jakimś ekranie; inaczej prawy górny róg głównego ekranu.
    private func restoredOrigin() -> NSPoint {
        if let saved = UserDefaults.standard.array(forKey: Self.originKey) as? [Double], saved.count == 2 {
            let frame = NSRect(x: saved[0], y: saved[1], width: Self.side, height: Self.side)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { return frame.origin }
        }
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        return NSPoint(x: area.maxX - Self.side - 12, y: area.maxY - Self.side - 8)
    }
}

/// Cel kliknięcia i przeciągania: kliknięcie bez ruchu woła `onClick`, przeciągnięcie `onMoved`. Przechwytuje wszystkie
/// zdarzenia myszy, więc widok SwiftUI w środku ich nie połyka.
private final class ChipView: NSView {
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = window.frame.origin
        window.performDrag(with: event)
        if window.frame.origin == start { onClick?() } else { onMoved?() }
    }
}
