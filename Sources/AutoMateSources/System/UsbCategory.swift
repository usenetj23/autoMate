import Foundation

/// Kategoria urządzenia USB wyznaczana z klas interfejsów (HID, pamięć masowa, wideo, dźwięk) i producenta.
public enum UsbCategory: String, CaseIterable, Sendable {
    case keyboard, mouse, storage, camera, audio, phone, printer, other

    public struct Interface: Hashable, Sendable {
        public let interfaceClass: Int, subclass: Int, protocolCode: Int
        public init(interfaceClass: Int, subclass: Int = 0, protocolCode: Int = 0) {
            self.interfaceClass = interfaceClass
            self.subclass = subclass
            self.protocolCode = protocolCode
        }
    }

    private static let appleVendor = 0x05ac

    /// Telefon i tablet Apple rozpoznaje producent plus nazwa (iPhone, iPad, iPod); reszta wynika z klas interfejsów.
    /// Urządzenie złożone ma **wszystkie** pasujące kategorie (mysz z interfejsem klawiatury do makr, odbiornik Unifying):
    /// wyzwalacz `@mouse` ma pasować do takiej myszy bez względu na kolejność interfejsów. Bez żadnej pasującej: `[.other]`.
    public static func categories(vendor: Int, name: String, interfaces: [Interface]) -> [UsbCategory] {
        if vendor == appleVendor, ["iphone", "ipad", "ipod"].contains(where: { name.lowercased().contains($0) }) { return [.phone] }
        let found = [keyboard, mouse, storage, camera, audio, printer].filter { candidate in interfaces.contains(where: candidate.matches) }
        return found.isEmpty ? [.other] : found
    }

    /// Pierwsza kategoria z `categories` (zgodność wsteczna).
    public static func classify(vendor: Int, name: String, interfaces: [Interface]) -> UsbCategory {
        categories(vendor: vendor, name: name, interfaces: interfaces)[0]
    }

    private func matches(_ interface: Interface) -> Bool {
        switch self {
        case .keyboard: interface.interfaceClass == 3 && interface.protocolCode == 1
        case .mouse: interface.interfaceClass == 3 && interface.protocolCode == 2
        case .storage: interface.interfaceClass == 8
        case .camera: interface.interfaceClass == 14
        case .audio: interface.interfaceClass == 1
        case .printer: interface.interfaceClass == 7
        case .phone, .other: false
        }
    }
}
