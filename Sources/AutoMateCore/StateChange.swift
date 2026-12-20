import Foundation

/// Pojedyncza zmiana stanu opublikowana przez `StateStore`.
public struct StateChange: Sendable, Equatable {
    public let key: StateKey
    public let old: StateValue?
    /// `nil` oznacza, że klucz przestał istnieć.
    public let new: StateValue?
    public let at: Date
    public let sourceID: String

    public init(key: StateKey, old: StateValue?, new: StateValue?, at: Date, sourceID: String) {
        self.key = key
        self.old = old
        self.new = new
        self.at = at
        self.sourceID = sourceID
    }
}
