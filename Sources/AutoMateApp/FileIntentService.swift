import AutoMateCore
import AutoMateFiles
import Foundation

/// Implementacja `FileIntentServing` na `FileRuleManager`.
public final class FileIntentService: FileIntentServing, @unchecked Sendable {
    private let manager: FileRuleManager

    public init(manager: FileRuleManager) { self.manager = manager }

    public func folders() async -> [IntentBridge.FolderInfo] {
        let loaded = manager.load()
        return loaded.set.folders.map { .init(id: $0.id, path: $0.path, enabled: $0.enabled, previewOnly: $0.previewOnly, ruleCount: $0.rules.count) }
    }

    public func run(folderID: UUID, preview: Bool) async -> String {
        _ = manager.load()
        let outcome = preview ? FileRunOutcome(results: await manager.plan(folderID: folderID), executed: false) : await manager.run(folderID: folderID)
        return Self.summary(outcome.results, executed: outcome.executed)
    }

    public func process(paths: [String], folderID: UUID?, preview: Bool) async -> String {
        _ = manager.load()
        var byFolder: [UUID: [String]] = [:]
        var orphans = 0
        for path in paths {
            if let folderID { byFolder[folderID, default: []].append(path) }
            else if let folder = manager.folderCovering(path: path) { byFolder[folder.id, default: []].append(path) }
            else { orphans += 1 }
        }
        var lines: [String] = []
        for (id, list) in byFolder.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let outcome = await manager.process(paths: list, folderID: id, preview: preview)
            if let refusal = outcome.refusal { lines.append(refusal) } else { lines.append(Self.summary(outcome.results, executed: outcome.executed)) }
            orphans += outcome.refusal == nil ? outcome.outside : 0
        }
        if orphans > 0 { lines.append(L("Pominięto \(orphans) plików: żaden włączony folder ich nie obejmuje.")) }
        return lines.isEmpty ? L("Nic do zrobienia.") : lines.joined(separator: "\n")
    }

    public func setFolderEnabled(_ id: UUID, _ enabled: Bool) async throws { try await mutate(id) { $0.enabled = enabled } }

    public func setFolderPreviewOnly(_ id: UUID) async throws { try await mutate(id) { $0.previewOnly = true } }

    private func mutate(_ id: UUID, _ change: (inout WatchedFolder) -> Void) async throws {
        var set = manager.load().set
        guard let index = set.folders.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        change(&set.folders[index])
        try await manager.save(set)
    }

    public func recentActions(limit: Int) async -> [String] {
        let entries = (try? manager.history(HistoryFilter(), limit: max(1, min(limit, 100)))) ?? []
        let format = Date.ISO8601FormatStyle()
        return entries.map { "\($0.timestamp.formatted(format)) [\($0.status.rawValue)] \($0.ruleName): \($0.action) \($0.sourcePath)\($0.destinationPath.map { " → \($0)" } ?? "")" }
    }

    public func undoLastBatch() async -> String {
        let entries = (try? manager.history(HistoryFilter(status: .applied), limit: 50)) ?? []
        guard let batch = entries.first(where: \.undoable)?.batchID else { return L("Nie ma nic do cofnięcia.") }
        let results = manager.undoBatch(batch)
        let undone = results.filter { $0.status == .undone }.count
        let refused = results.count - undone
        return L("Cofnięto \(undone) z \(results.count) akcji") + (refused > 0 ? L(" (\(refused) odmówiono: \(results.compactMap { $0.status == .undone ? nil : $0.message }.first ?? ""))") : "") + "."
    }

    public func status() async -> String {
        let status = await manager.status()
        let folders = manager.load().set.folders
        let unavailable = status.folders.values.filter { if case .unavailable = $0 { true } else { false } }.count
        var text = L("Folderów: \(folders.count), niedostępnych: \(unavailable), w trybie podglądu: \(folders.filter(\.previewOnly).count)")
        if let error = status.error { text += L(". Błąd: \(error)") }
        return text
    }

    static func summary(_ results: [RuleRunResult], executed: Bool) -> String {
        let matched = results.filter { !$0.matched.isEmpty }.count
        let failed = results.filter(\.failed).count
        return (executed ? L("Wykonano") : L("Podgląd (nic nie zmieniono)")) + L(": plików \(results.count), z pasującą regułą \(matched)") + (failed > 0 ? L(", błędów \(failed)") : "") + "."
    }
}
