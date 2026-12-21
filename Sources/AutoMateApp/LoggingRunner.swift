import Foundation
import AutoMateActions
import AutoMateRules

/// Dekorator wypisujący na stderr każdą akcję tuż przed jej wykonaniem (tryb `--verbose`).
/// Obejmuje akcje reguł (`run`) i wyzwalaczy (`execute`).
struct LoggingRunner: ActionRunning, ActionExecuting {
    let base: any ActionRunning & ActionExecuting
    let write: @Sendable (String) -> Void

    func run(_ action: ActionSpec, forRule rule: String) async {
        await logged(action, rule) { await base.run(action, forRule: rule) }
    }

    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome {
        await logged(action, rule) { await base.execute(action, forRule: rule) }
    }

    private func logged<Result>(
        _ action: ActionSpec, _ rule: String, _ body: () async -> Result
    ) async -> Result {
        let summary = Self.summary(action)
        write("akcja [\(rule)] start: \(summary)")
        let result = await body()
        // Porażka jest zgłaszana osobno ("BŁĄD akcji"); tu tylko koniec wykonania.
        write("akcja [\(rule)] koniec: \(summary)")
        return result
    }

    /// Bez treści skryptu i wejścia skrótu: log trafia do plików launchd i mógłby ujawnić dane.
    static func summary(_ action: ActionSpec) -> String {
        switch action {
        case .shortcut(let name, _): "shortcut \"\(name)\""
        case .appleScript: "applescript"
        case .notification: "notify"  // bez tytułu: po podstawieniu {detail} może zawierać treść wiadomości
        case .intermezzo(let path): "intermezzo \"\(path)\""
        case .engf(let command): "engf \"\(command)\""
        case .speak: "speak"          // bez treści: to może być prywatna wiadomość
        }
    }
}

/// `execute` tylko zwraca wynik (silnik wyzwalaczy zapisuje go w `RunLog`), a `onFailure` mostka woła
/// wyłącznie `run`. Ten dekorator domyka tę lukę, żeby porażki wyzwalaczy trafiały do tego samego
/// dziennika co porażki reguł. Anulowanie przy zatrzymaniu demona nie jest porażką akcji.
struct FailureReportingRunner: ActionRunning, ActionExecuting {
    let base: any ActionRunning & ActionExecuting
    let onFailure: @Sendable (ActionFailure) -> Void

    /// `run` zgłasza porażki sam (mostek ma ten sam `onFailure`).
    func run(_ action: ActionSpec, forRule rule: String) async {
        await base.run(action, forRule: rule)
    }

    func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome {
        let outcome = await base.execute(action, forRule: rule)
        if case .failure(let reason) = outcome, !Task.isCancelled {
            onFailure(ActionFailure(rule: rule, action: action, reason: reason))
        }
        return outcome
    }
}
