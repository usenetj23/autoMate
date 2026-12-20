import Foundation

/// Limity rozmiaru bazy dziennika. Bez nich `history` rosła w nieskończoność (jedno „Uruchom teraz” w podglądzie zapisało 22 tys. wpisów),
/// a wpisy o usuniętych plikach nigdy nie znikały.
public struct FileHistoryRetention: Equatable, Sendable {
    /// Dziennik: wpisy starsze niż tyle dni są usuwane…
    public var historyMaxAgeDays: Int
    /// …ale zawsze zostaje tyle najnowszych (żeby po długiej przerwie dało się jeszcze cofnąć ostatnie akcje).
    public var historyMinKeep: Int
    /// Twardy sufit liczby wpisów, także dla świeżych (seria podglądów po 20 tys. wpisów).
    public var historyMaxKeep: Int
    /// Pamięć ścieżek: wpisy niewidziane od tylu dni (plik usunięty z zewnątrz, dysk odłączony na długo).
    public var pathsMaxAgeDays: Int
    /// Daty dopasowań: usuwane tylko dla plików, których nie zna już pamięć ścieżek, i starsze niż tyle dni.
    public var matchesMaxAgeDays: Int
    /// Historia wywołań reguł (`rule_check`): wpisy starsze niż tyle dni. Dodatkowo obowiązuje stały limit 20 000 najnowszych.
    public var checksMaxAgeDays: Int

    public init(historyMaxAgeDays: Int = 90, historyMinKeep: Int = 5_000, historyMaxKeep: Int = 50_000,
                pathsMaxAgeDays: Int = 180, matchesMaxAgeDays: Int = 180, checksMaxAgeDays: Int = 90) {
        self.historyMaxAgeDays = historyMaxAgeDays
        self.historyMinKeep = historyMinKeep
        self.historyMaxKeep = historyMaxKeep
        self.pathsMaxAgeDays = pathsMaxAgeDays
        self.matchesMaxAgeDays = matchesMaxAgeDays
        self.checksMaxAgeDays = checksMaxAgeDays
    }

    public static let standard = FileHistoryRetention()
    /// Po usunięciu tylu wierszy plik jest kompaktowany (`VACUUM`), bo samo `DELETE` nie zmniejsza pliku na dysku.
    static let compactThreshold = 1_000
}

public struct FileHistoryRetentionReport: Equatable, Sendable {
    public var historyDeleted = 0
    public var pathsDeleted = 0
    public var matchesDeleted = 0
    public var checksDeleted = 0
    public var compacted = false
    public var totalDeleted: Int { historyDeleted + pathsDeleted + matchesDeleted + checksDeleted }
}

extension FileHistoryStore {
    /// Stosuje limity; idempotentne. Przy dużym sprzątaniu kompaktuje plik (checkpoint WAL + `VACUUM`).
    @discardableResult
    public func applyRetention(_ policy: FileHistoryRetention = .standard, now: Date = Date()) throws -> FileHistoryRetentionReport {
        var report = FileHistoryRetentionReport()
        let day: TimeInterval = 86_400
        let historyCutoff = FileHistoryDates.format(now.addingTimeInterval(-Double(policy.historyMaxAgeDays) * day))
        let matchCutoff = FileHistoryDates.format(now.addingTimeInterval(-Double(policy.matchesMaxAgeDays) * day))
        let pathCutoff = now.addingTimeInterval(-Double(policy.pathsMaxAgeDays) * day)

        report.historyDeleted = try deleteHistory(olderThan: historyCutoff, keepingNewest: policy.historyMinKeep)
        report.historyDeleted += try pruneHistory(keepingNewest: policy.historyMaxKeep)
        report.pathsDeleted = try purgePaths(notSeenSince: pathCutoff)
        report.matchesDeleted = try deleteOrphanMatches(olderThan: matchCutoff)
        report.checksDeleted = try deleteChecks(olderThan: FileHistoryDates.format(now.addingTimeInterval(-Double(policy.checksMaxAgeDays) * day)))
        if report.totalDeleted >= FileHistoryRetention.compactThreshold { report.compacted = (try? compact()) != nil }
        return report
    }
}
