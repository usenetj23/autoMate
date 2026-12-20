/// Wsad zmian emitowany przez źródło: klucze ustawiane i klucze usuwane.
/// Niezmiennik: `values` i `removed` są rozłączne.
public struct StateUpdate: Sendable, Equatable {
    public let values: [StateKey: StateValue]
    public let removed: Set<StateKey>

    public init(set values: [StateKey: StateValue] = [:], removing removed: Set<StateKey> = []) {
        self.values = values.filter { !removed.contains($0.key) }
        self.removed = removed
    }

    public static func set(_ key: StateKey, _ value: StateValue) -> StateUpdate {
        StateUpdate(set: [key: value])
    }

    public static func remove(_ key: StateKey) -> StateUpdate {
        StateUpdate(removing: [key])
    }

    public var isEmpty: Bool { values.isEmpty && removed.isEmpty }

    /// Scala dwa update'y; późniejszy (`other`) wygrywa dla każdego klucza.
    public func merged(with other: StateUpdate) -> StateUpdate {
        let keptValues = values.filter { !other.removed.contains($0.key) && other.values[$0.key] == nil }
        let keptRemoved = removed.filter { other.values[$0] == nil }
        return StateUpdate(
            set: keptValues.merging(other.values) { _, new in new },
            removing: keptRemoved.union(other.removed)
        )
    }
}
