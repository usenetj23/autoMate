import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Observation

/// Lista z katalogu systemu, której wczytanie mogło się nie udać.
public enum CatalogList: Hashable, Sendable {
    case vpn, calendars, events, apps, devices, monitors, choices, shortcuts
}

/// Model edytora wyzwalacza: szkic, walidacja, listy z systemu i podgląd kalendarza (bez SwiftUI).
@MainActor @Observable
public final class TriggerEditorModel {
    public var draft: Trigger
    public private(set) var vpnServices: [VPNServiceStatus] = []
    public private(set) var calendars: [CalendarInfo] = []
    public private(set) var apps: [NamedRef] = []
    public private(set) var devices: [NamedRef] = []
    public private(set) var monitors: [NamedRef] = []
    /// Lista wyboru dla Wi-Fi, USB, wolumenów i kamer (w formularzu jest jeden rodzaj naraz).
    public private(set) var choices: [NamedRef] = []
    /// Ostatnia znana lokalizacja (podgląd godzin słońca).
    public private(set) var sunCoordinate: Coordinate?
    public private(set) var shortcuts: [ShortcutInfo] = []
    /// Wynik ostatniego skanowania „Wykryj urządzenia” (Bluetooth w zasięgu).
    public private(set) var nearbyFound: [BLEFound] = []
    public private(set) var isScanningNearby = false
    public private(set) var nearbyScanError: String?
    /// Czy skanowanie już się odbyło (do komunikatu o pustym wyniku: wyłączony Bluetooth wygląda tak samo jak brak urządzeń).
    public private(set) var hasScannedNearby = false
    /// Błąd wczytania danej listy (pozostałe listy są mimo to pokazane).
    public private(set) var loadError: [CatalogList: String] = [:]
    /// Brak zgody na kalendarze: widok pokazuje przycisk „Otwórz Ustawienia”.
    public var calendarsDenied: Bool { !deniedLists.isEmpty }
    private var deniedLists: Set<CatalogList> = []
    public private(set) var previewEvents: [CalendarEvent] = []
    /// Odmowa zgody potrzebnej temu rodzajowi wyzwalacza (Dostępność, Bluetooth).
    public private(set) var deniedPermission: Permission?
    /// Głosy i wyjścia audio dla akcji „Czytaj na głos”; wczytywane na żądanie widoku (`loadSpeechChoices`), nie przy otwarciu formularza.
    public private(set) var speechVoices: [NamedRef] = []
    public private(set) var speechOutputs: [NamedRef] = []
    public private(set) var speechChoicesLoaded = false
    /// Zwracany przy wpisywaniu tytułu: tryb ma przetrwać chwilę, gdy pole jest puste (`title == nil`).
    var pendingTitleMode: TextPattern.Mode = .contains
    /// Treść ostatniego zapisu; porównanie z nią daje `hasChanges`.
    private var baseline: Trigger
    /// Nowy szkic, jeszcze niezapisany; po pierwszym zapisie to już zwykły wyzwalacz (np. można go usunąć).
    public private(set) var isNew: Bool
    /// Tekst pól liczbowych, zmienionych w tym formularzu. Reszta pól pokazuje wartość ze szkicu.
    var numericTexts: [NumericField: String] = [:]
    /// To samo dla pól z liczbą rzeczywistą (współrzędne).
    var decimalTexts: [DecimalField: String] = [:]

    @ObservationIgnored private let existingNames: Set<String>
    @ObservationIgnored private let catalog: any SystemCatalog
    @ObservationIgnored private let now: () -> Date
    var currentDate: Date { now() }
    @ObservationIgnored private var loaded: Set<CatalogList> = []

    public static let previewDays = 7

    public init(
        draft: Trigger, existingNames: Set<String>, catalog: any SystemCatalog, isNew: Bool = false,
        now: @escaping () -> Date = Date.init
    ) {
        self.draft = draft
        self.baseline = draft
        self.isNew = isNew
        self.existingNames = existingNames
        self.catalog = catalog
        self.now = now
    }

    public var validationErrors: [String] {
        numericProblems + decimalProblems + TriggerValidation.problems(normalizedDraft, existingNames: existingNames)
    }

    /// Szkic w postaci do zapisu: nazwa bez skrajnych spacji, pusta grupa to brak grupy.
    public var normalizedDraft: Trigger {
        var trigger = draft
        trigger.name = draft.name.trimmingCharacters(in: .whitespaces)
        let group = draft.group?.trimmingCharacters(in: .whitespaces)
        trigger.group = group?.isEmpty == true ? nil : group
        return trigger
    }

    /// Niepoprawny tekst w polu liczbowym też jest zmianą: szkicu nie ruszył, ale formularz pokazuje co innego.
    public var hasChanges: Bool { isNew || !numericProblems.isEmpty || !decimalProblems.isEmpty || normalizedDraft != baseline }

    /// Po udanym zapisie: szkic staje się nową bazą porównania.
    public func markSaved() {
        draft = normalizedDraft
        baseline = draft
        isNew = false
        numericTexts = [:]
        decimalTexts = [:]
    }

    // MARK: - Wczytywanie

    /// Wczytuje tylko listy potrzebne dla rodzaju wyzwalacza (nie wywołuje np. zgody na kalendarze
    /// dla VPN) oraz skróty; błąd jednej listy nie przerywa pozostałych.
    public func load() async {
        let catalog = self.catalog
        async let shortcutsResult = Self.capture { try await catalog.shortcuts() }
        switch draft.kind {
        case .vpn:
            accept(await Self.capture { try await catalog.vpnServices() }, .vpn) { self.vpnServices = $0 }
        case .calendar:
            accept(await Self.capture { try await catalog.calendars() }, .calendars) { self.calendars = $0 }
            await refreshPreview()
        case .app, .clipboard:
            apps = await catalog.applications()
            loaded.insert(.apps)
        case .window:
            apps = await catalog.applications()
            loaded.insert(.apps)
            deniedPermission = await catalog.isDenied(.accessibility) ? .accessibility : nil
        case .bluetooth:
            devices = await catalog.bluetoothDevices()
            loaded.insert(.devices)
            deniedPermission = await catalog.isDenied(.bluetooth) ? .bluetooth : nil
        case .monitor:
            monitors = await catalog.monitors()
            loaded.insert(.monitors)
        case .wifi:
            choices = await catalog.wifiNetworks()
            loaded.insert(.choices)
            deniedPermission = await catalog.isDenied(.location) ? .location : nil
        case .usb:
            choices = await catalog.usbDevices()
            loaded.insert(.choices)
        case .volume:
            choices = await catalog.volumes()
            loaded.insert(.choices)
        case .reminder:
            let result = await Self.capture { try await catalog.reminderLists() }
            accept(result, .choices) { self.choices = $0 }
            if case .failure(let error) = result, (error as? SourceError) == .denied(.reminders) {
                deniedPermission = .reminders
            } else {
                deniedPermission = nil
            }
        case .camera:
            choices = await catalog.cameras()
            loaded.insert(.choices)
        case .sun:
            sunCoordinate = await catalog.sunCoordinate()
            deniedPermission = await catalog.isDenied(.location) ? .location : nil
        case .focus:
            deniedPermission = await catalog.isDenied(.focus) ? .focus : nil
        case .bleNearby:
            deniedPermission = await catalog.isDenied(.bluetooth) ? .bluetooth : nil
        case .place:
            sunCoordinate = await catalog.sunCoordinate()
            deniedPermission = await catalog.isDenied(.location) ? .location : nil
        case .audioOutput:
            choices = await catalog.audioOutputs()
            loaded.insert(.choices)
        case .messageReceived:
            deniedPermission = await catalog.isDenied(.fullDiskAccess) ? .fullDiskAccess : nil
        case .power, .sleepWake, .screenLock, .session, .lid, .appearance, .time, .lan, .audio, .folder, .hotkey,
             .music, .activity, .mouse, .capture, .network, .idle, .displayCount, .pressure, .resource, .fileContent, .intermezzo, .engf:
            break
        }
        accept(await shortcutsResult, .shortcuts) { self.shortcuts = $0 }
    }

    public func loadSpeechChoices() async {
        async let voices = catalog.speechVoices()
        async let outputs = catalog.audioOutputs()
        let (loadedVoices, loadedOutputs) = await (voices, outputs)
        speechVoices = loadedVoices
        speechOutputs = loadedOutputs
        speechChoicesLoaded = true
    }

    /// Skanuje urządzenia Bluetooth LE w pobliżu (kilka sekund); wynik w `nearbyFound`, błąd w `nearbyScanError`.
    /// Drugie wywołanie w trakcie skanowania nic nie robi.
    public func scanNearbyBluetooth() async {
        guard case .bleNearby = draft.kind, !isScanningNearby else { return }
        isScanningNearby = true
        nearbyScanError = nil
        let catalog = self.catalog
        do {
            nearbyFound = try await catalog.scanNearbyBluetooth()
        } catch {
            nearbyFound = []
            nearbyScanError = userMessage(error, prefix: L("Nie udało się przeskanować urządzeń"))
        }
        hasScannedNearby = true
        isScanningNearby = false
    }

    /// „Odśwież listę” w wyborze skrótu.
    public func refreshShortcuts() async {
        let catalog = self.catalog
        accept(await Self.capture { try await catalog.shortcuts() }, .shortcuts) { self.shortcuts = $0 }
    }

    /// Pobiera wydarzenia na 7 dni od „teraz” (tylko dla wyzwalacza kalendarza).
    public func refreshPreview() async {
        guard case .calendar = draft.kind else { return }
        let start = now()
        let end = start.addingTimeInterval(TimeInterval(Self.previewDays) * 86_400)
        let catalog = self.catalog
        accept(await Self.capture { try await catalog.events(from: start, to: end) }, .events) {
            self.previewEvents = $0
        }
    }

    private static func capture<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private func accept<T>(_ result: Result<T, Error>, _ list: CatalogList, apply: (T) -> Void) {
        switch result {
        case .success(let value):
            apply(value)
            loaded.insert(list)
            loadError[list] = nil
            deniedLists.remove(list)
        case .failure(let error):
            loaded.remove(list)
            loadError[list] = Self.message(for: error)
            if (error as? SourceError) == .denied(.calendars) {
                deniedLists.insert(list)
            } else {
                deniedLists.remove(list)
            }
        }
    }

    private static func message(for error: Error) -> String {
        if (error as? SourceError) == .denied(.calendars) { return L("Brak zgody na dostęp do kalendarzy.") }
        if (error as? SourceError) == .denied(.reminders) { return L("Brak zgody na dostęp do Przypomnień.") }
        return userMessage(error, prefix: L("Nie udało się wczytać listy"))
    }

    // MARK: - Podgląd kalendarza

    /// Wydarzenia z najbliższych 7 dni; `matches` liczy dokładnie ta sama logika co w demonie.
    public var calendarPreview: [(event: CalendarEvent, matches: Bool)] {
        guard let matcher = draft.calendarMatcher else { return [] }
        let matching = Set(
            CalendarEvaluator.matchingEvents(previewEvents, matcher: matcher, filter: .default).map(\.occurrenceID))
        return previewEvents.sorted { $0.start < $1.start }.map { ($0, matching.contains($0.occurrenceID)) }
    }

    /// Najbliższy przyszły moment odpalenia; okno liczy ta sama funkcja co w demonie.
    public var nextFire: Date? {
        guard let matcher = draft.calendarMatcher else { return nil }
        let current = now()
        var moments: [Date] = []
        for event in CalendarEvaluator.matchingEvents(previewEvents, matcher: matcher, filter: .default) {
            guard let window = CalendarEvaluator.fireWindow(of: event, matcher: matcher) else { continue }
            if draft.events.contains(.started) { moments.append(window.start) }
            if draft.events.contains(.ended) { moments.append(window.end) }
        }
        return moments.filter { $0 > current }.min()
    }

    /// Ostrzeżenie: pasujące wydarzenia, dla których przesunięcia nie zostawiają żadnego momentu odpalenia.
    public var emptyWindowWarning: String? {
        guard let matcher = draft.calendarMatcher else { return nil }
        let empty = visiblePreview.filter { $0.matches && CalendarEvaluator.fireWindow(of: $0.event, matcher: matcher) == nil }
        guard !empty.isEmpty else { return nil }
        return L("Przesunięcia są zbyt duże: wyzwalacz nie zadziała dla \(empty.count) z pasujących wydarzeń ")
            + L("(moment startu wypada po momencie końca).")
    }

    public func adoptTitle(from event: CalendarEvent) {
        guard case .calendar(var spec) = draft.kind else { return }
        spec.title = TextPattern(mode: .equals, value: event.title)
        draft.kind = .calendar(spec)
    }

    // MARK: - Odwołania do nieistniejących elementów

    /// VPN, skróty i urządzenia z wyzwalacza, których nie ma już w systemie (tylko dla wczytanych list).
    public var missingReferences: [String] {
        var out: [String] = []
        if case .vpn(let services) = draft.kind, loaded.contains(.vpn) {
            // Demon dopasowuje VPN po nazwie (`vpn.active` to zbiór nazw), nie po identyfikatorze.
            let known = Set(vpnServices.map(\.name))
            out += services.filter { !known.contains($0.name) }.map { L("VPN „\($0.name)” nie istnieje w systemie") }
        }
        if case .bluetooth(let refs) = draft.kind, loaded.contains(.devices) {
            let known = Set(devices.map(\.id))
            out += refs.filter { !known.contains($0.id) }.map { L("Urządzenie „\($0.name)” nie istnieje w systemie") }
        }
        if loaded.contains(.shortcuts) {
            let names = Set(shortcuts.map(\.name))
            let ids = Set(shortcuts.compactMap(\.id))
            var seen = Set<String>()
            for shortcut in referencedShortcuts where seen.insert(shortcut.name).inserted {
                if !names.contains(shortcut.name), !(shortcut.id.map(ids.contains) ?? false) {
                    out.append(L("Skrót „\(shortcut.name)” nie istnieje w systemie"))
                }
            }
        }
        return out
    }

    private var referencedShortcuts: [ShortcutRef] { draft.referencedShortcuts }

    /// Skróty przemianowane w systemie (ten sam identyfikator, inna nazwa). Demon uruchamia po nazwie,
    /// więc bez przepięcia wyzwalacz zgłosi błąd.
    public var renamedShortcuts: [(old: String, new: String)] {
        guard loaded.contains(.shortcuts) else { return [] }
        let names = Set(shortcuts.map(\.name))
        var seen = Set<String>()
        return referencedShortcuts.compactMap { ref in
            guard !names.contains(ref.name), seen.insert(ref.name).inserted, let id = ref.id,
                  let current = shortcuts.first(where: { $0.id == id }) else { return nil }
            return (ref.name, current.name)
        }
    }

    /// „Przepnij”: zastępuje przemianowane skróty ich aktualnymi nazwami.
    public func relinkRenamedShortcuts() {
        let renames = Dictionary(uniqueKeysWithValues: renamedShortcuts.map { ($0.old, $0.new) })
        func relink(_ action: TriggerAction) -> TriggerAction {
            guard let shortcut = action.shortcut, let name = renames[shortcut.name] else { return action }
            return TriggerAction(shortcut: ShortcutRef(name: name, id: shortcut.id), notify: action.notify, intermezzo: action.intermezzo, engf: action.engf, speak: action.speak)
        }
        draft.defaultAction = draft.defaultAction.map(relink)
        draft.eventActions = draft.eventActions.mapValues(relink)
    }
}
