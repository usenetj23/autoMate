import AutoMateApp
import AutoMateFiles
import Foundation

/// Co GUI reguł plikowych potrzebuje od reszty programu; w testach atrapa, produkcyjnie `FileRuleManager`.
public protocol FileRulesServing: Sendable {
    func load() -> LoadedFileRules
    /// Walidacja i zapis atomowy; błąd rzuca bez dotykania pliku.
    func save(_ set: FileRuleSet) async throws
    func status() async -> FileRuleHost.Status
    func plan(folderID: UUID) async -> [RuleRunResult]
    func run(folderID: UUID) async -> FileRunOutcome
    func history(_ filter: HistoryFilter, limit: Int) throws -> [HistoryEntry]
    func undo(entryID: Int64) -> UndoResult
    func undoBatch(_ batchID: UUID) -> [UndoResult]
    func clearHistory() throws -> Int
    /// Test jednej reguły w podanej postaci, także niezapisanej (podgląd tylko tej reguły).
    func planRule(folderID: UUID, rule: FileRule) async -> [RuleRunResult]
    var isFilesPaused: Bool { get }
    func setFilesPaused(_ paused: Bool) async
    /// Dziennik sprawdzeń reguł folderu.
    func checks(folderID: UUID, outcome: RuleCheckOutcome?, limit: Int) throws -> [RuleCheck]
    func clearChecks(folderID: UUID) throws -> Int
}

extension FileRulesServing {
    public func planRule(folderID: UUID, rule: FileRule) async -> [RuleRunResult] { [] }
    public var isFilesPaused: Bool { false }
    public func setFilesPaused(_ paused: Bool) async {}
    public func checks(folderID: UUID, outcome: RuleCheckOutcome?, limit: Int) throws -> [RuleCheck] { [] }
    public func clearChecks(folderID: UUID) throws -> Int { 0 }
}

extension FileRuleManager: FileRulesServing {
    public func history(_ filter: HistoryFilter, limit: Int) throws -> [HistoryEntry] {
        try history(filter, limit: limit, offset: 0)
    }
}
