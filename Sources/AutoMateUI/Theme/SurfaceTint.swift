import Foundation

struct RGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double
}

/// Kolor wybrany przez użytkownika dla motywów „Kolorowane” i „Szkło”.
enum SurfaceTint {
    /// Granat domyślnego motywu.
    static let defaultHex = "1C2638"

    static func rgb(fromHex hex: String) -> RGB? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        return RGB(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func resolved(hex: String?) -> RGB {
        hex.flatMap(rgb(fromHex:)) ?? rgb(fromHex: defaultHex) ?? RGB(red: 0.11, green: 0.15, blue: 0.22)
    }

    /// Góra to sam kolor, dół ten sam odcień, dużo ciemniejszy.
    static func gradient(hex: String?) -> (top: RGB, bottom: RGB) {
        let top = resolved(hex: hex)
        let k = 0.45
        return (top, RGB(red: top.red * k, green: top.green * k, blue: top.blue * k))
    }

    static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
