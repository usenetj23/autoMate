import Foundation
import AutoMateCore

/// Akcja w opisie reguły; wykonuje ją Action Bridge.
public enum ActionSpec: Sendable, Equatable {
    case shortcut(name: String, input: String?)
    case appleScript(String)
    case notification(title: String, body: String?)
    /// Polecenie dla Intermezzo: ścieżka po `intermezzo://` (zob. `IntermezzoCommand`).
    case intermezzo(path: String)
    /// Polecenie dla eNGF (zob. `EngfCommand`).
    case engf(command: String)
    /// Przeczytanie tekstu na głos (`say`): opcjonalny głos i urządzenie wyjścia (UID); nieobecne urządzenie = cisza, nie głośniki.
    case speak(text: String, voice: String?, deviceUID: String?)
}

/// Reguła: "gdy warunek (utrzymany przez `hold`) staje się prawdziwy → `onEnter`,
/// gdy przestaje być prawdziwy → `onExit`".
public struct Rule: Sendable, Equatable {
    public let name: String
    public let when: Condition
    /// Warunek musi być prawdziwy nieprzerwanie tak długo, zanim odpali się `onEnter`.
    public let hold: Duration?
    /// Odpal `onEnter`, gdy warunek jest prawdziwy już przy starcie silnika (także po ponownym `start()`).
    public let runOnStart: Bool
    public let onEnter: [ActionSpec]
    public let onExit: [ActionSpec]

    public init(
        name: String, when: Condition, hold: Duration? = nil, runOnStart: Bool = false,
        onEnter: [ActionSpec] = [], onExit: [ActionSpec] = []
    ) {
        self.name = name
        self.when = when
        self.hold = hold
        self.runOnStart = runOnStart
        self.onEnter = onEnter
        self.onExit = onExit
    }

    public var keys: Set<StateKey> { when.keys }
}
