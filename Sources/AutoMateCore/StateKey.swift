/// Hierarchiczny klucz stanu, np. `network.wifi.ssid`.
///
/// Klucz zakończony `.*` jest wzorcem prefiksowym (`app.window.*`) i ma sens
/// po stronie źródeł (`EventSource.provides`). Reguły odwołują się do kluczy konkretnych.
public struct StateKey: Hashable, Comparable, Codable, Sendable,
                        ExpressibleByStringLiteral, CustomStringConvertible {
    public let raw: String

    public init(_ raw: String) { self.raw = raw }
    public init(stringLiteral value: String) { self.raw = value }

    public init(from decoder: any Decoder) throws {
        self.raw = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    public var description: String { raw }

    public static func < (lhs: StateKey, rhs: StateKey) -> Bool { lhs.raw < rhs.raw }

    /// Czy ten klucz (lub wzorzec) obejmuje podany klucz konkretny.
    public func covers(_ key: StateKey) -> Bool {
        guard raw.hasSuffix(".*") else { return raw == key.raw }
        return key.raw.hasPrefix(String(raw.dropLast()))   // zostawia kropkę: "app.window."
    }

    /// Klucz statusu źródła, publikowany przez `SourceRegistry`.
    public static func sourceStatus(_ sourceID: String) -> StateKey {
        StateKey("source.\(sourceID).status")
    }
}
