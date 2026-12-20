import AutoMateCore
import AutoMateApp
import AutoMateFiles
import Foundation
import Observation

/// „Stan reguł” jak w Hazelu: co obserwuje silnik, które foldery są niedostępne i co ostatnio zrobiły reguły.
@MainActor @Observable
public final class FileStatusModel: Identifiable {
    public struct FolderLine: Equatable, Identifiable, Sendable {
        public var id: UUID
        public var path: String
        public var state: String
        public var ruleSummary: String
    }

    public private(set) var folders: [FolderLine] = []
    public private(set) var recent: [String] = []
    public private(set) var paused = false
    public private(set) var error: String?
    @ObservationIgnored private let service: any FileRulesServing

    public init(service: any FileRulesServing) { self.service = service }

    public func refresh(set: FileRuleSet) async {
        let status = await service.status()
        paused = service.isFilesPaused
        error = status.error
        folders = set.folders.map { folder in
            let state: String
            if !folder.enabled { state = L("wyłączony") }
            else if case .unavailable(let reason)? = status.folders[folder.id] { state = L("niedostępny: \(reason)") }
            else if folder.previewOnly { state = L("podgląd (nic nie zmienia)") }
            else { state = L("działa") }
            let rules = folder.rules
            return FolderLine(id: folder.id, path: folder.path, state: state,
                              ruleSummary: L("\(rules.filter(\.enabled).count) z \(rules.count) reguł włączonych"))
        }
        let entries = (try? service.history(HistoryFilter(), limit: 15)) ?? []
        recent = entries.map { "\($0.timestamp.formatted(date: .abbreviated, time: .shortened)) · \($0.ruleName): \($0.action) \(($0.sourcePath as NSString).lastPathComponent) [\(HistoryBatchSections.label($0.status))]" }
    }
}
