import AutoMateCore
import AutoMateApp
import AutoMateFiles
import Foundation
import Observation

/// „Co by się stało” dla folderu i „Uruchom teraz”. Podgląd niczego nie zmienia; wykonanie na folderze, który nie jest w trybie podglądu,
/// wymaga potwierdzenia, a folder w trybie podglądu jest tylko podglądany (program mówi to wprost).
@MainActor @Observable
public final class FilePreviewModel: Identifiable {
    public let folder: WatchedFolder
    public private(set) var rows: [FilePlanReport.Row] = []
    public private(set) var summary = ""
    public private(set) var isLoading = false
    public private(set) var isConfirmingRun = false
    /// `nil`, dopóki nic nie uruchamiano; `true`, gdy pliki faktycznie zmieniono.
    public private(set) var lastRunWasExecuted: Bool?
    public private(set) var message: String?
    /// Ustawia widok: formularz reguły ma niezapisane zmiany, więc silnik pracowałby na starej wersji.
    public var hasUnsavedChanges = false
    @ObservationIgnored private let service: any FileRulesServing
    @ObservationIgnored private let currentFolder: @MainActor () -> WatchedFolder?
    /// Test jednej reguły: podgląd ocenia tylko tę regułę; „Uruchom teraz” jest wtedy niedostępne.
    /// Testowana reguła (szkic z formularza albo zapisana); `nil` = podgląd całego folderu.
    public let rule: FileRule?
    public var allowsRun: Bool { rule == nil }
    @ObservationIgnored private var generation = 0

    /// `currentFolder` zwraca **aktualny** stan folderu: tryb podglądu mógł się zmienić po utworzeniu modelu, a pytanie o potwierdzenie
    /// musi dotyczyć stanu z chwili kliknięcia, nie migawki.
    public init(
        folder: WatchedFolder, service: any FileRulesServing, rule: FileRule? = nil, currentFolder: @escaping @MainActor () -> WatchedFolder? = { nil }
    ) {
        self.rule = rule
        self.folder = folder
        self.service = service
        self.currentFolder = currentFolder
    }

    private var liveFolder: WatchedFolder { currentFolder() ?? folder }

    public var canRun: Bool { !hasUnsavedChanges && !isLoading }

    public func refresh() async {
        generation += 1
        let mine = generation
        isLoading = true
        let results: [RuleRunResult]
        if let rule { results = await service.planRule(folderID: folder.id, rule: rule) } else { results = await service.plan(folderID: folder.id) }
        guard mine == generation else { return }                              // nowsze żądanie wyprzedziło to
        isLoading = false
        show(results)
    }

    /// Folder z wykonaniem pyta o potwierdzenie; folder w podglądzie jest tylko podglądany, bez pytania.
    public func requestRun() async {
        guard !hasUnsavedChanges else {
            message = L("Reguły mają niezapisane zmiany: zapisz je, a potem uruchom (silnik działa na zapisanej wersji).")
            return
        }
        if liveFolder.previewOnly { await performRun() } else { isConfirmingRun = true }
    }

    /// Bez sprawdzania `isConfirmingRun`: SwiftUI zamyka alert (→ `cancelRun`) zanim wystartuje `Task` przycisku, więc flaga bywa
    /// już wyzerowana (jak w `FileRulesModel.confirmExecution`). Woła to tylko przycisk „Uruchom” alertu.
    public func confirmRun() async {
        isConfirmingRun = false
        await performRun()
    }

    public func cancelRun() { isConfirmingRun = false }

    private func performRun() async {
        generation += 1
        let mine = generation
        isLoading = true
        let outcome = await service.run(folderID: folder.id)
        guard mine == generation else { return }
        isLoading = false
        lastRunWasExecuted = outcome.executed
        message = outcome.executed ? nil : L("Folder jest w trybie podglądu: nic nie zmieniono. Wyłącz podgląd w ustawieniach folderu, żeby reguły działały.")
        show(outcome.results)
    }

    private func show(_ results: [RuleRunResult]) {
        rows = FilePlanReport.rows(for: results, in: folder)
        summary = FilePlanReport.summary(for: results, in: folder)
    }
}
