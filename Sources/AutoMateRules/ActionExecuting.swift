/// Wynik wykonania akcji: potrzebny m.in. do statusu „ostatnie uruchomienie".
public enum ActionOutcome: Sendable, Equatable {
    case success
    case failure(String)
}

/// Wykonawca akcji zwracający wynik (w odróżnieniu od `ActionRunning`, które go zgłasza tylko na bok).
public protocol ActionExecuting: Sendable {
    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome
}
