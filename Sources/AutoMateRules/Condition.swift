import Foundation
import AutoMateCore

/// Warunek reguły nad stanem (`StateKey` → `StateValue`).
///
/// Semantyka braku klucza: każde porównanie jest fałszywe (także `is_not`), poza `exists`.
/// Dzięki temu "nie wiem" nigdy nie odpala reguły przez przypadek; negację wyrażasz `not`.
public indirect enum Condition: Sendable, Equatable {
    case all([Condition])
    case any([Condition])
    case not(Condition)
    case compare(key: StateKey, op: Operator, value: StateValue?)

    public enum Operator: String, Sendable, CaseIterable {
        case `is`, isNot = "is_not", gt, gte, lt, lte, contains, exists
    }

    /// Wszystkie klucze, od których zależy warunek (podstawa zapotrzebowania `retain`).
    public var keys: Set<StateKey> {
        switch self {
        case .all(let items), .any(let items): items.reduce(into: []) { $0.formUnion($1.keys) }
        case .not(let item): item.keys
        case .compare(let key, _, _): [key]
        }
    }

    public func evaluate(_ state: [StateKey: StateValue]) -> Bool {
        switch self {
        case .all(let items): items.allSatisfy { $0.evaluate(state) }
        case .any(let items): items.contains { $0.evaluate(state) }
        case .not(let item): !item.evaluate(state)
        case .compare(let key, let op, let expected): Self.compare(state[key], op, expected)
        }
    }

    private static func compare(_ actual: StateValue?, _ op: Operator, _ expected: StateValue?) -> Bool {
        if op == .exists {
            let wanted = expected.map { $0 == .bool(true) } ?? true
            return (actual != nil) == wanted
        }
        guard let actual, let expected else { return false }
        switch op {
        case .is: return equal(actual, expected)
        case .isNot: return !equal(actual, expected)
        case .gt: return ordered(actual, expected).map { $0 > 0 } ?? false
        case .gte: return ordered(actual, expected).map { $0 >= 0 } ?? false
        case .lt: return ordered(actual, expected).map { $0 < 0 } ?? false
        case .lte: return ordered(actual, expected).map { $0 <= 0 } ?? false
        case .contains: return contains(actual, expected)
        case .exists: return false
        }
    }

    private static func number(_ value: StateValue) -> Double? {
        switch value {
        case .int(let n): Double(n)
        case .double(let n): n
        default: nil
        }
    }

    private static func equal(_ a: StateValue, _ b: StateValue) -> Bool {
        if let x = number(a), let y = number(b) { return x == y }
        return a == b
    }

    /// Znak różnicy (<0, 0, >0) lub `nil`, gdy typy nie są porównywalne.
    private static func ordered(_ a: StateValue, _ b: StateValue) -> Double? {
        if let x = number(a), let y = number(b) { return x == y ? 0 : (x < y ? -1 : 1) }
        if case .date(let x) = a, case .date(let y) = b {
            return x == y ? 0 : (x < y ? -1 : 1)
        }
        return nil
    }

    private static func contains(_ actual: StateValue, _ needle: StateValue) -> Bool {
        guard case .string(let text) = needle else { return false }
        switch actual {
        case .set(let items): return items.contains { $0.caseInsensitiveCompare(text) == .orderedSame }
        case .string(let value): return value.localizedCaseInsensitiveContains(text)
        default: return false
        }
    }
}
