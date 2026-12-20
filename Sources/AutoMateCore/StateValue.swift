import Foundation

/// Wartość stanu. Ograniczony zestaw typów upraszcza porównania w silniku reguł.
public enum StateValue: Hashable, Codable, Sendable,
                        ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                        ExpressibleByStringLiteral {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case date(Date)
    case set(Set<String>)

    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(stringLiteral value: String) { self = .string(value) }
}
