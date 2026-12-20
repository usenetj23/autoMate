import CoreGraphics

/// Kiedy macOS „parkuje” ikonę w pasku menu: przy przepełnionym pasku (lub gdy menedżer paska coś ukrywa)
/// zamiast miejsca dostaje ona okno o zerowej wysokości przy początku układu albo leżące za notchem.
/// Czysta logika, bez AppKit, żeby dało się ją testować.
enum MenuBarParking {
    static func isParked(
        windowFrame: CGRect?, isWindowVisible: Bool, screenFrames: [CGRect], notchGaps: [CGRect]
    ) -> Bool {
        guard let frame = windowFrame, isWindowVisible, frame.height >= 1 else { return true }
        guard screenFrames.contains(where: { $0.intersects(frame) }) else { return true }
        return notchGaps.contains { $0.intersects(frame) }
    }
}

/// Kiedy pokazywać pływającą ikonę zastępczą.
enum StatusChipMode: String, CaseIterable, Sendable {
    case auto, always, never

    static let defaultsKey = "statusChipMode"
    /// Czy pozycja w pasku menu w ogóle istnieje (false = tylko launcher menedżera paska lub pływająca ikona).
    static let barIconKey = "statusBarIconEnabled"

    init(stored: String?) {
        self = stored.flatMap(StatusChipMode.init(rawValue:)) ?? .auto
    }

    func wantsChip(parked: Bool) -> Bool {
        switch self {
        case .auto: parked
        case .always: true
        case .never: false
        }
    }
}
