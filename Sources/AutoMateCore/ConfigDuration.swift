/// Czas zapisany w konfiguracji: liczba z jednostką `ms`, `s`, `m` lub `h` (np. `500ms`, `30s`, `5m`).
public enum ConfigDuration {
    /// Górny limit chroni przed wartościami, które przepełniają `Duration`.
    public static let maxSeconds: Double = 30 * 24 * 3600

    /// `nil`, gdy brak jednostki, wartość jest ujemna/nieskończona/NaN albo przekracza `maxSeconds`.
    public static func parse(_ text: String) -> Duration? {
        let units: [(suffix: String, scale: Double)] = [("ms", 0.001), ("s", 1), ("m", 60), ("h", 3600)]
        guard let unit = units.first(where: { text.hasSuffix($0.suffix) }),
              let amount = Double(text.dropLast(unit.suffix.count)),
              amount.isFinite, amount >= 0, amount * unit.scale <= maxSeconds
        else { return nil }
        return .seconds(amount * unit.scale)
    }
}
