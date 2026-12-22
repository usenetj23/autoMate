import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Observation

/// Zapis zablokowany przez `TriggerListModel.saveBlockedReason`.
public struct SaveBlocked: LocalizedError, Equatable {
    public let reason: String
    public var errorDescription: String? { reason }
}

/// Model listy wyzwalaczy: grupowanie, wyszukiwanie i zapis zmian (bez SwiftUI).
@MainActor @Observable
public final class TriggerListModel {
    public private(set) var triggers: [Trigger]
    public var searchText = ""
    public private(set) var saveError: String?
    /// Ostatnie uruchomienia; kontroler aktualizuje je ze strumienia `RunLog.updates()`.
    public var lastRuns: [UUID: TriggerRun]
    /// Skróty znane systemowi; `nil`, dopóki lista nie została wczytana (wtedy nic nie jest oznaczane).
    public var knownShortcuts: [ShortcutInfo]?
    /// Statusy źródeł (`id` → `source.<id>.status`) z demona, gdy okno jest otwarte.
    public var sourceStatuses: [String: String] = [:]
    /// Powód, dla którego zapis jest teraz zabroniony (zepsuty plik: zapis nadpisałby jego treść).
    public var saveBlockedReason: String? {
        didSet {
            // Komunikat o blokadzie znika razem z nią; inne błędy zapisu zostają.
            if saveBlockedReason == nil, let oldValue, saveError == oldValue { saveError = nil }
        }
    }
    /// Wołane po udanym zapisie (kontroler przekazuje plik demonowi od razu, bez czekania na obserwatora).
    @ObservationIgnored public var onSaved: (() -> Void)?

    @ObservationIgnored private let save: ([Trigger]) throws -> Void

    public init(
        triggers: [Trigger], save: @escaping ([Trigger]) throws -> Void,
        lastRuns: [UUID: TriggerRun] = [:]
    ) {
        self.triggers = triggers
        self.save = save
        self.lastRuns = lastRuns
    }

    public func lastRun(for id: UUID) -> TriggerRun? { lastRuns[id] }

    /// Komunikat, gdy któryś skrót wyzwalacza nie zadziała: demon uruchamia po nazwie, więc skrót
    /// przemianowany też tu trafia.
    public func shortcutProblem(for trigger: Trigger) -> String? {
        guard let knownShortcuts else { return nil }
        let names = Set(knownShortcuts.map(\.name))
        let missing = trigger.referencedShortcuts.map(\.name).first { !names.contains($0) }
        return missing.map { L("Nie ma skrótu „\($0)”") }
    }

    /// Dlaczego włączony wyzwalacz nie może teraz działać, np. „Brak zgody: Dostępność”.
    public func sourceProblem(for trigger: Trigger) -> String? {
        guard trigger.enabled else { return nil }
        return trigger.sourceIDs.sorted().lazy.compactMap { self.sourceStatuses[$0] }
            .compactMap(Self.problem(forStatus:)).first
    }

    private static let permissionNames: [String: String] = [
        Permission.accessibility.rawValue: L("Dostępność"),
        Permission.automation.rawValue: L("Automatyzacja"),
        Permission.bluetooth.rawValue: "Bluetooth",
        Permission.location.rawValue: L("Lokalizacja"),
        Permission.fullDiskAccess.rawValue: L("Pełny dostęp do dysku"),
        Permission.calendars.rawValue: L("Kalendarze"),
        Permission.reminders.rawValue: L("Przypomnienia"),
    ]

    private static func problem(forStatus status: String) -> String? {
        let parts = status.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "denied": return L("Brak zgody: \(permissionNames[parts[1]] ?? parts[1])")
        case "unavailable":
            return parts[1] == CalendarSource.awaitingAccessReason ? L("Czeka na zgodę") : L("Niedostępne: \(parts[1])")
        default: return nil
        }
    }

    /// Lista zmieniona poza GUI (przeładowanie `triggers.yaml`): bez zapisu, bo plik już ją zawiera.
    public func applyExternal(_ updated: [Trigger]) {
        guard updated != triggers else { return }
        replaceTriggers(updated)
    }

    /// Nowa lista; ostatnie uruchomienia usuniętych wyzwalaczy znikają razem z nimi.
    private func replaceTriggers(_ updated: [Trigger]) {
        triggers = updated
        let ids = Set(updated.map(\.id))
        lastRuns = lastRuns.filter { ids.contains($0.key) }
    }

    /// Sekcje: grupa albo (bez grupy) polska nazwa typu; sortowane po tytule, w sekcji po nazwie.
    public var sections: [(title: String, triggers: [Trigger])] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let visible = query.isEmpty ? triggers : triggers.filter { $0.name.localizedCaseInsensitiveContains(query) }
        let grouped = Dictionary(grouping: visible) { trigger in
            trigger.group.flatMap { $0.isEmpty ? nil : $0 } ?? TriggerKindInfo.title(forTypeName: trigger.kind.typeName)
        }
        return grouped.keys.sorted(by: Self.isOrderedBefore).map { title in
            (title: title, triggers: grouped[title, default: []].sorted { Self.isOrderedBefore($0.name, $1.name) })
        }
    }

    // MARK: - Zmiany

    public func upsert(_ trigger: Trigger) throws {
        var updated = triggers
        if let index = updated.firstIndex(where: { $0.id == trigger.id }) {
            updated[index] = trigger
        } else {
            updated.append(trigger)
        }
        try commit(updated)
    }

    public func delete(_ trigger: Trigger) throws {
        try commit(triggers.filter { $0.id != trigger.id })
    }

    public func toggle(_ trigger: Trigger) throws {
        guard var current = triggers.first(where: { $0.id == trigger.id }) else { return }
        current.enabled.toggle()
        try upsert(current)
    }

    /// Zapisuje nową listę; dopiero po sukcesie zastępuje stan (błąd zostawia listę bez zmian).
    private func commit(_ updated: [Trigger]) throws {
        if let saveBlockedReason {
            saveError = saveBlockedReason
            throw SaveBlocked(reason: saveBlockedReason)
        }
        do {
            try save(updated)
            replaceTriggers(updated)
            saveError = nil
            onSaved?()
        } catch {
            saveError = userMessage(error, prefix: L("Nie udało się zapisać wyzwalaczy"))
            throw error
        }
    }

    private static func isOrderedBefore(_ a: String, _ b: String) -> Bool {
        let order = a.localizedCaseInsensitiveCompare(b)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }
}
