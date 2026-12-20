import AutoMateApp
import Foundation

/// Stan aplikacji pokazywany przez ikonę, menu i okno.
public struct AppStatus: Equatable, Sendable {
    public var paused = false
    public var configError: String?
    public var triggersError: String?
    /// Demon jeszcze nie zgłosił wyniku startu, więc lista wyzwalaczy może być niepełna.
    public var startupPending: Bool

    public init(
        paused: Bool = false, configError: String? = nil, triggersError: String? = nil, startupPending: Bool = false
    ) {
        self.paused = paused
        self.configError = configError
        self.triggersError = triggersError
        self.startupPending = startupPending
    }

    /// Symbol SF ikony w pasku menu; błąd jest ważniejszy niż wstrzymanie.
    public var symbolName: String {
        if configError != nil || triggersError != nil { return "exclamationmark.triangle" }
        return paused ? "pause.circle" : "bolt.horizontal.circle"
    }

    /// Błędy do pokazania, z nazwą pliku.
    public var errorMessages: [String] {
        [configError.map { "config.yaml: \($0)" }, triggersError.map { "triggers.yaml: \($0)" }].compactMap { $0 }
    }

    /// Raport dotyczy tylko sprawdzonych plików (`nil` w raporcie to „bez błędu” albo „nie zmieniony”),
    /// więc błąd pliku niesprawdzonego zostaje.
    public mutating func apply(_ report: LoadReport, checkedConfig: Bool = true, checkedTriggers: Bool = true) {
        if checkedConfig { configError = report.configError }
        if checkedTriggers { triggersError = report.triggersError }
    }

    /// Pierwszy raport demona po starcie: dopiero od niego wolno zapisywać `triggers.yaml`.
    public mutating func finishStartup(_ report: LoadReport) {
        startupPending = false
        apply(report)
    }
}
