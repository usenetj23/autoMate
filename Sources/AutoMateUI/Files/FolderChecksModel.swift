import AutoMateCore
import AutoMateFiles
import Foundation
import Observation

/// „Historia wywołań” folderu: które reguły oceniały które pliki i z jakim wynikiem (pasuje, nie pasuje, nieznane, już zadziałała).
@MainActor @Observable
public final class FolderChecksModel {
    public private(set) var checks: [RuleCheck] = []
    public var filter: RuleCheckOutcome? { didSet { if oldValue != filter { Task { await refresh() } } } }
    public private(set) var error: String?
    /// Strona pełnej historii; lista w szczegółach folderu pokazuje tylko `recentCount` najnowszych sprawdzeń.
    public static let pageSize = 300
    public static let recentCount = 15
    public private(set) var isShowingFull = false
    @ObservationIgnored private var loadLimit = FolderChecksModel.pageSize
    @ObservationIgnored private let service: any FileRulesServing
    public let folderID: UUID

    public init(folderID: UUID, service: any FileRulesServing) {
        self.folderID = folderID
        self.service = service
    }

    public func refresh() async {
        do {
            checks = try service.checks(folderID: folderID, outcome: filter, limit: loadLimit)
            error = nil
        } catch {
            self.error = L("Nie można odczytać historii wywołań: \(String(describing: error))")
        }
    }

    public var recent: [RuleCheck] { Array(checks.prefix(Self.recentCount)) }
    public var hasOlder: Bool { checks.count > Self.recentCount }
    public var hasMoreOlder: Bool { checks.count >= loadLimit }

    public func openFull() async {
        isShowingFull = true
        await refresh()
    }

    public func loadOlder() async {
        loadLimit += Self.pageSize
        await refresh()
    }

    /// Zamknięcie okna zwalnia wczytane strony.
    public func closeFull() async {
        isShowingFull = false
        loadLimit = Self.pageSize
        await refresh()
    }

    public func clear() async {
        _ = try? service.clearChecks(folderID: folderID)
        await refresh()
    }

    /// Podsumowanie dla widocznych wierszy.
    public var summary: String {
        let counts = Dictionary(grouping: checks, by: \.outcome).mapValues(\.count)
        return L("z ostatnich \(checks.count): pasuje \(counts[.matched] ?? 0), nie pasuje \(counts[.notMatched] ?? 0), nieznane \(counts[.unknown] ?? 0), już zadziałała \(counts[.alreadyApplied] ?? 0)")
    }
}
