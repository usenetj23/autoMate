import AutoMateCore
import AutoMateApp
import AutoMateFiles
import Foundation
import Observation

/// Dziennik akcji: lista pogrupowana w partie (jeden plik albo jedno „Uruchom teraz”), filtr statusu, cofanie wpisu i całej partii,
/// czyszczenie z potwierdzeniem.
@MainActor @Observable
public final class FileHistoryModel {
    public struct Batch: Identifiable, Equatable {
        public let id: UUID
        public let entries: [HistoryEntry]
        public var date: Date { entries.map(\.timestamp).max() ?? .distantPast }
        public var hasUndoable: Bool { entries.contains { $0.status == .applied && $0.undoable } }
    }

    /// Strona pełnego logu (okno „Pełny log”); lista główna pokazuje tylko `recentCount` najnowszych wpisów.
    public static let pageSize = 300
    public static let recentCount = 15

    public private(set) var entries: [HistoryEntry] = []
    public private(set) var isShowingFullLog = false
    @ObservationIgnored private var loadLimit = FileHistoryModel.pageSize
    public var statusFilter: HistoryStatus?
    public private(set) var message: String?
    public private(set) var isConfirmingClear = false
    @ObservationIgnored private let service: any FileRulesServing

    public init(service: any FileRulesServing) { self.service = service }

    /// Lista główna: partie z `recentCount` najnowszych wpisów.
    public var batches: [Batch] { Self.group(entries.prefix(Self.recentCount)) }
    /// Pełny log: wszystko, co dotąd wczytano.
    public var allBatches: [Batch] { Self.group(entries) }
    /// Są wpisy poza listą główną, więc warto pokazać przycisk pełnego logu.
    public var hasOlderEntries: Bool { entries.count > Self.recentCount }
    /// Baza może mieć jeszcze starsze wpisy niż wczytane (przycisk „Wczytaj starsze”).
    public var hasMoreOlder: Bool { entries.count >= loadLimit }

    /// Partie od najnowszej; wpisy w partii od najnowszego.
    private static func group<S: Sequence<HistoryEntry>>(_ source: S) -> [Batch] {
        var order: [UUID] = []
        var grouped: [UUID: [HistoryEntry]] = [:]
        for entry in source {
            if grouped[entry.batchID] == nil { order.append(entry.batchID) }
            grouped[entry.batchID, default: []].append(entry)
        }
        return order.map { Batch(id: $0, entries: grouped[$0] ?? []) }.sorted { $0.date > $1.date }
    }

    public func refresh() async {
        do {
            entries = try service.history(HistoryFilter(status: statusFilter), limit: loadLimit)
        } catch {
            entries = []
            message = L("Nie udało się odczytać historii: \(String(describing: error))")
        }
    }

    public func openFullLog() async {
        isShowingFullLog = true
        await refresh()
    }

    public func loadOlder() async {
        loadLimit += Self.pageSize
        await refresh()
    }

    /// Zamknięcie okna zwalnia wczytane strony: lista główna znów trzyma tylko pierwszą stronę.
    public func closeFullLog() async {
        isShowingFullLog = false
        loadLimit = Self.pageSize
        await refresh()
    }

    public func canUndo(_ entry: HistoryEntry) -> Bool { entry.status == .applied && entry.undoable }

    public func undo(_ entry: HistoryEntry) async {
        guard let id = entry.id else { return }
        let result = service.undo(entryID: id)
        message = result.status == .undone ? L("Cofnięto.") : (result.message ?? L("Nie udało się cofnąć."))
        await refresh()
    }

    public func undoBatch(_ batchID: UUID) async {
        let results = service.undoBatch(batchID)
        let done = results.filter { $0.status == .undone }.count
        message = results.isEmpty ? L("W tej partii nie ma nic do cofnięcia.")
            : done == results.count ? L("Cofnięto \(done) z \(results.count) wpisów.")
            : L("Cofnięto \(done) z \(results.count) wpisów. \(results.first { $0.status != .undone }?.message ?? "")")
        await refresh()
    }

    public func requestClear() { isConfirmingClear = true }
    public func cancelClear() { isConfirmingClear = false }

    /// Bez sprawdzania flagi (zob. `FilePreviewModel.confirmRun`): alert zdążył ją wyzerować, zanim przycisk zadziałał.
    public func confirmClear() async {
        isConfirmingClear = false
        do {
            let removed = try service.clearHistory()
            await refresh()
            message = L("Wyczyszczono \(removed) wpisów dziennika.")
        } catch {
            message = L("Nie udało się wyczyścić historii: \(String(describing: error))")
        }
    }
}
