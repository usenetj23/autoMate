import AutoMateCore
import AutoMateActions
import AutoMateTriggers
import Foundation
import Observation

/// Co pokazuje prawa kolumna okna.
public enum WindowRoute: Hashable, Sendable {
    case none, add, settings
    case trigger(UUID)
}

/// Sekcja okna głównego.
public enum WindowSection: String, CaseIterable, Sendable {
    case triggers, files

    var title: String {
        switch self {
        case .triggers: L("Wyzwalacze")
        case .files: L("Pliki")
        }
    }
}

/// Działania wymagające demona lub systemu; w testach atrapy.
public struct WindowActions: Sendable {
    public var runNow: @Sendable (UUID, TriggerEvent, String?) async -> Void
    public var sendNotification: @Sendable (String, String) async throws -> Void
    /// Otwiera `triggers.yaml` w edytorze; `false`, gdy się nie udało.
    public var openTriggersFile: @Sendable () -> Bool

    public init(
        runNow: @escaping @Sendable (UUID, TriggerEvent, String?) async -> Void,
        sendNotification: @escaping @Sendable (String, String) async throws -> Void,
        openTriggersFile: @escaping @Sendable () -> Bool = { false }
    ) {
        self.runNow = runNow
        self.sendNotification = sendNotification
        self.openTriggersFile = openTriggersFile
    }
}

/// Model okna: nawigacja, cykl życia edytora i działania z formularza (bez SwiftUI).
@MainActor @Observable
public final class MainWindowModel {
    public let list: TriggerListModel
    public let settings: SettingsModel
    /// Reguły plikowe; `nil`, gdy program działa bez silnika plików (wtedy nie ma przełącznika sekcji).
    public var fileRules: FileRulesModel?
    public var fileRulesService: (any FileRulesServing)?
    @ObservationIgnored private var storedFilesUI: FilesUIState?
    /// Stan widoków sekcji „Pliki” (tworzony przy pierwszym użyciu i trzymany przez całe życie okna).
    var filesUI: FilesUIState? {
        if storedFilesUI == nil, let service = fileRulesService { storedFilesUI = FilesUIState(service: service) }
        return storedFilesUI
    }
    public private(set) var section: WindowSection = .triggers
    /// Sekcja czekająca na decyzję „odrzuć niezapisane zmiany reguły plikowej”.
    public private(set) var pendingSection: WindowSection?

    public func requestSection(_ new: WindowSection) {
        guard new != section else { return }
        if section == .files, fileRules?.hasUnsavedChanges == true { pendingSection = new } else { section = new }
    }

    public func confirmSectionSwitch() {
        guard let target = pendingSection else { return }
        pendingSection = nil
        fileRules?.discardAndContinue()
        section = target
    }

    public func cancelSectionSwitch() { pendingSection = nil }
    public private(set) var route: WindowRoute = .none
    public private(set) var editor: TriggerEditorModel?
    /// Cel nawigacji czekający na decyzję „odrzuć zmiany”.
    public private(set) var pendingRoute: WindowRoute?
    public private(set) var isRunningNow = false
    /// Wynik „Wyślij testowe”; `nil`, gdy nie ma czego pokazać.
    public private(set) var notificationMessage: String?
    /// Nie udało się otworzyć zepsutego `triggers.yaml`.
    public private(set) var openTriggersError: String?
    public let triggersPath: String
    public var ruleNames: [String] = []
    public var status = AppStatus() {
        didSet {
            list.saveBlockedReason = saveBlockedReason
        }
    }

    @ObservationIgnored private let catalog: any SystemCatalog
    @ObservationIgnored private let actions: WindowActions
    @ObservationIgnored private let now: () -> Date

    public init(
        list: TriggerListModel, settings: SettingsModel, catalog: any SystemCatalog, actions: WindowActions,
        triggersPath: String = "triggers.yaml", now: @escaping () -> Date = Date.init
    ) {
        self.triggersPath = triggersPath
        self.list = list
        self.settings = settings
        self.catalog = catalog
        self.actions = actions
        self.now = now
    }

    /// Zapis zastępuje cały plik, więc nie wolno go wykonać ani na zepsutym pliku, ani przed pierwszym
    /// raportem demona (lista w modelu mogłaby być niepełna).
    private var saveBlockedReason: String? {
        if status.triggersError != nil {
            return L("Plik \(triggersPath) ma błąd. Popraw go, zanim zapiszesz zmiany: zapis nadpisałby jego treść.")
        }
        return status.startupPending ? L("autoMate wciąż wczytuje wyzwalacze. Spróbuj za chwilę.") : nil
    }

    /// „Otwórz” przy błędzie pliku wyzwalaczy.
    public func openTriggersFile() {
        openTriggersError = actions.openTriggersFile() ? nil : L("Nie udało się otworzyć \(triggersPath).")
    }

    /// Ile wyzwalaczy faktycznie działa: przy wstrzymaniu żaden.
    public var activeTriggerCount: Int { status.paused ? 0 : list.triggers.filter(\.enabled).count }

    public func lastRunText(_ run: TriggerRun) -> String { WhenText.lastRun(run, now: now()) }

    // MARK: - Nawigacja

    /// Niezapisane zmiany wstrzymują przejście do czasu decyzji użytkownika.
    /// Ustawienia programu z dowolnej sekcji (także z „Pliki”): przełącza na „Wyzwalacze” i otwiera ustawienia.
    public func openSettings() { openSettings(tab: nil) }

    func openSettings(tab: SettingsTab?) {
        if let tab { settings.tab = tab }
        requestSection(.triggers)
        if section == .triggers { navigate(to: .settings) }
    }

    public func navigate(to destination: WindowRoute) {
        guard destination != route else { return }
        if editor?.hasChanges == true {
            pendingRoute = destination
        } else {
            go(to: destination)
        }
    }

    public func discardAndContinue() {
        guard let destination = pendingRoute else { return }
        pendingRoute = nil
        go(to: destination)
    }

    public func keepEditing() { pendingRoute = nil }

    private func go(to destination: WindowRoute) {
        notificationMessage = nil
        route = destination
        if case .trigger(let id) = destination, let trigger = list.triggers.first(where: { $0.id == id }) {
            editor = makeEditor(trigger, isNew: false)
        } else {
            editor = nil
        }
    }

    private func makeEditor(_ trigger: Trigger, isNew: Bool) -> TriggerEditorModel {
        let others = list.triggers.filter { $0.id != trigger.id }.map(\.name)
        return TriggerEditorModel(
            draft: trigger, existingNames: Set(others), catalog: catalog, isNew: isNew, now: now)
    }

    /// Kafelek na ekranie „Dodaj”. Formularz powstaje dopiero po wybraniu typu, a typ jest już stały.
    public func beginAdding(kindID: String) {
        let taken = Set(list.triggers.map(\.name))
        guard let draft = Trigger.newDraft(kindID: kindID, existingNames: taken) else { return }
        notificationMessage = nil
        editor = makeEditor(draft, isNew: true)
        route = .trigger(draft.id)
    }

    // MARK: - Formularz

    public func saveEditor() {
        guard let editor, editor.validationErrors.isEmpty else { return }
        do {
            try list.upsert(editor.normalizedDraft)
            editor.markSaved()
        } catch {
            // Treść jest w `list.saveError`, szkic zostaje do poprawki.
        }
    }

    /// „Anuluj”: nowy szkic znika, istniejący wraca do zapisanej wersji.
    public func cancelEditor() {
        guard let editor else { return }
        if editor.isNew, !list.triggers.contains(where: { $0.id == editor.draft.id }) {
            go(to: .add)
        } else if let saved = list.triggers.first(where: { $0.id == editor.draft.id }) {
            self.editor = makeEditor(saved, isNew: false)
        }
    }

    public func deleteEditing() {
        guard let editor, let saved = list.triggers.first(where: { $0.id == editor.draft.id }) else { return }
        do {
            try list.delete(saved)
            go(to: .none)
        } catch {
            // Treść jest w `list.saveError`.
        }
    }

    public func toggleEnabled(_ trigger: Trigger) {
        do {
            try list.toggle(trigger)
        } catch {
            return  // Treść jest w `list.saveError`.
        }
        // Otwarty, niezmieniony formularz pokazuje nowy stan; ze zmianami zostaje szkic użytkownika.
        if let editor, editor.draft.id == trigger.id, !editor.hasChanges,
           let updated = list.triggers.first(where: { $0.id == trigger.id }) {
            self.editor = makeEditor(updated, isNew: false)
        }
    }

    public func runNow(_ event: TriggerEvent) async {
        guard let editor, !isRunningNow else { return }
        isRunningNow = true
        defer { isRunningNow = false }
        await actions.runNow(editor.draft.id, event, editor.sampleDetail)
    }

    public func sendTestNotification() async {
        guard let editor else { return }
        let (title, body) = editor.testNotification
        do {
            try await actions.sendNotification(title, body)
            notificationMessage = L("Wysłano testowe powiadomienie.")
        } catch {
            notificationMessage = userMessage(error, prefix: L("Nie udało się wysłać"))
        }
    }

    // MARK: - Zmiany z zewnątrz

    /// Przeładowany `triggers.yaml`. Otwarty formularz bez zmian przechodzi na nową wersję; ze zmianami zostaje
    /// szkic użytkownika. Zapis z tego okna wraca tu z tą samą treścią, więc formularza nie przebudowuje.
    public func applyExternal(_ triggers: [Trigger]) {
        list.applyExternal(triggers)
        guard let editor, !editor.hasChanges else { return }
        let updated = triggers.first { $0.id == editor.draft.id }
        if let updated, updated != editor.draft {
            self.editor = makeEditor(updated, isNew: false)
        } else if updated == nil {
            go(to: .none)
        }
    }

    /// Zamknięcie okna: formularz i jego dane znikają, nic po nim nie zostaje.
    public func windowClosed() {
        pendingRoute = nil
        go(to: .none)
        fileRules?.close()
        storedFilesUI = nil                                   // historia, podgląd i test reguły nie zostają w pamięci po zamknięciu
    }
}
