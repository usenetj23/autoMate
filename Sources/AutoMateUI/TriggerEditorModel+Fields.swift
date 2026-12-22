import AutoMateCore
import AutoMateActions
import AutoMateSources
import AutoMateTriggers
import Foundation

/// Do której akcji odnoszą się pola formularza: domyślnej czy osobnej dla zdarzenia.
public enum ActionScope: Hashable, Sendable {
    case all
    case event(TriggerEvent)
}

/// Wiersz listy wyboru (VPN, kalendarz, aplikacja, urządzenie).
public struct ChoiceRow: Identifiable, Equatable, Sendable {
    public let ref: NamedRef
    public var isSelected: Bool
    /// Zaznaczony element, którego nie ma już w systemie.
    public var isMissing = false
    public var id: String { ref.id }
}

// Pola wspólne i akcje: szkic jest enumem z danymi, więc widoki dostają tu proste odczyty i zapisy.
extension TriggerEditorModel {
    public var groupText: String {
        get { draft.group ?? "" }
        set { draft.group = newValue.isEmpty ? nil : newValue }
    }

    // MARK: - Pola liczbowe

    /// Tekst pola: wpisany przez użytkownika, a bez edycji wartość ze szkicu.
    public func numericText(_ field: NumericField) -> String {
        numericTexts[field] ?? draftValue(field).map(String.init) ?? ""
    }

    /// Przy każdym naciśnięciu klawisza: poprawny tekst od razu trafia do szkicu; niepoprawny zostaje w polu,
    /// a szkic ma ostatnią poprawną wartość i `validationErrors` blokuje zapis.
    public func setNumericText(_ text: String, for field: NumericField) {
        numericTexts[field] = text
        switch NumericInput.parse(text, field: field) {
        case .invalid: break
        case .empty: apply(nil, to: field)
        case .value(let number): apply(number, to: field)
        }
    }

    var numericProblems: [String] {
        NumericField.allCases.compactMap { field in
            guard let text = numericTexts[field], case .invalid(let message) = NumericInput.parse(text, field: field)
            else { return nil }
            return message
        }
    }

    private func draftValue(_ field: NumericField) -> Int? {
        switch (field, draft.kind) {
        case (.cooldown, _): return Int(draft.cooldown.components.seconds)
        case (.startOffset, .calendar(let spec)): return Self.minutes(spec.startOffset)
        case (.endOffset, .calendar(let spec)): return Self.minutes(spec.endOffset)
        case (.appDelay, .app(_, let delay)): return Int(delay.components.seconds)
        case (.batteryThreshold, .power(let threshold)): return threshold
        case (.timeEvery, .time(let schedule)): return schedule.every
        case (.timeMinute, .time(let schedule)): return schedule.minute
        case (.sunOffset, .sun(let spec)): return spec.offsetMinutes
        case (.audioMinPlaying, .audio(let minPlaying)): return Int(minPlaying.components.seconds)
        case (.idleMinutes, .idle(let threshold)): return Int(threshold.components.seconds / 60)
        case (.displayMinimum, .displayCount(let minimum)): return minimum
        case (.resourceThreshold, .resource(let spec)): return spec.threshold
        case (.placeRadius, .place(let region)): return region.radius
        case (.bleAbsent, .bleNearby(let match)): return match.absentSeconds
        default: return nil
        }
    }

    /// Pusty tekst (`nil`) to brak progu baterii, a w polach czasu 0, jak podpowiada pole.
    private func apply(_ number: Int?, to field: NumericField) {
        switch (field, draft.kind) {
        case (.cooldown, _):
            draft.cooldown = .seconds(number ?? 0)
        case (.startOffset, .calendar(var spec)):
            spec.startOffset = .seconds((number ?? 0) * 60)
            draft.kind = .calendar(spec)
        case (.endOffset, .calendar(var spec)):
            spec.endOffset = .seconds((number ?? 0) * 60)
            draft.kind = .calendar(spec)
        case (.appDelay, .app(let apps, _)):
            draft.kind = .app(apps: apps, delay: .seconds(number ?? 0))
        case (.batteryThreshold, .power):
            draft.kind = .power(batteryThreshold: number)
        case (.timeEvery, .time(var schedule)):
            schedule.every = number ?? 1
            draft.kind = .time(schedule)
        case (.timeMinute, .time(var schedule)):
            schedule.minute = number ?? 0
            draft.kind = .time(schedule)
        case (.sunOffset, .sun(var spec)):
            spec.offsetMinutes = number ?? 0
            draft.kind = .sun(spec)
        case (.audioMinPlaying, .audio):
            draft.kind = .audio(minPlaying: .seconds(number ?? 0))
        case (.idleMinutes, .idle):
            draft.kind = .idle(threshold: .seconds((number ?? 0) * 60))
        case (.displayMinimum, .displayCount):
            draft.kind = .displayCount(minimum: number ?? 0)
        case (.bleAbsent, .bleNearby(var match)):
            match.absentSeconds = number ?? 0
            draft.kind = .bleNearby(match)
        case (.placeRadius, .place(var region)):
            region.radius = number ?? 0
            draft.kind = .place(region)
        case (.resourceThreshold, .resource(var spec)):
            spec.threshold = number ?? 0
            draft.kind = .resource(spec)
        default:
            break
        }
    }

    /// „Słowa wejścia”: słowa zaznaczonych zdarzeń, a gdy nic nie zaznaczono, wszystkie dopuszczalne.
    public var inputWords: [String] {
        let selected = draft.kind.orderedEvents.filter(draft.events.contains)
        return (selected.isEmpty ? draft.kind.orderedEvents : selected).map(\.rawValue)
    }

    /// Ostrzeżenie (nie błąd): format pliku dopuszcza wyzwalacz bez akcji, ale taki nic nie zrobi.
    public var missingActionWarning: String? {
        let silent = draft.kind.orderedEvents.filter { draft.events.contains($0) && draft.action(for: $0) == nil }
        return silent.isEmpty ? nil : L("Wybierz skrót, powiadomienie, polecenie Intermezzo lub eNGF albo czytanie na głos, inaczej wyzwalacz nic nie zrobi.")
    }

    // MARK: - Akcje

    public func action(_ scope: ActionScope) -> TriggerAction? {
        switch scope {
        case .all: draft.defaultAction
        case .event(let event): draft.eventActions[event]
        }
    }

    public func setShortcut(_ shortcut: ShortcutInfo?, scope: ActionScope) {
        var action = self.action(scope) ?? TriggerAction()
        action.shortcut = shortcut.map { ShortcutRef(name: $0.name, id: $0.id) }
        store(action, scope: scope)
    }

    public func setNotify(_ notify: NotifyTemplate?, scope: ActionScope) {
        var action = self.action(scope) ?? TriggerAction()
        action.notify = notify
        store(action, scope: scope)
    }

    public func setIntermezzo(_ command: String?, scope: ActionScope) {
        var action = self.action(scope) ?? TriggerAction()
        action.intermezzo = command
        store(action, scope: scope)
    }

    public func engfCommand(_ scope: ActionScope) -> String? { action(scope)?.engf }

    public func setEngf(_ command: String?, scope: ActionScope) {
        var action = self.action(scope) ?? TriggerAction()
        action.engf = command
        store(action, scope: scope)
    }

    // MARK: - Czytanie na głos

    public func speak(_ scope: ActionScope) -> SpeakTemplate? { action(scope)?.speak }

    /// Szablon nowej akcji: dla wiadomości „nadawca: treść”, dla reszty nazwa wyzwalacza i zdarzenie.
    public var defaultSpeak: SpeakTemplate {
        SpeakTemplate(text: draft.kind.typeName == "messageReceived" ? L("Wiadomość od {item}: {detail}") : "{trigger}: {event}")
    }

    public func setSpeak(_ speak: SpeakTemplate?, scope: ActionScope) {
        var action = self.action(scope) ?? TriggerAction()
        action.speak = speak
        store(action, scope: scope)
    }

    private func updateSpeak(scope: ActionScope, _ change: (inout SpeakTemplate) -> Void) {
        guard var template = speak(scope) else { return }
        change(&template)
        setSpeak(template, scope: scope)
    }

    public func setSpeakText(_ text: String, scope: ActionScope) { updateSpeak(scope: scope) { $0.text = text } }
    public func setSpeakVoice(_ voice: String?, scope: ActionScope) { updateSpeak(scope: scope) { $0.voice = voice } }
    public func setSpeakDevice(_ device: NamedRef?, scope: ActionScope) { updateSpeak(scope: scope) { $0.device = device } }

    /// Wybrane wyjście, którego nie ma na liście obecnych urządzeń (np. rozłączone słuchawki). Fałsz, dopóki lista nie została wczytana.
    public func isSpeakDeviceMissing(scope: ActionScope) -> Bool {
        guard speechChoicesLoaded, let device = speak(scope)?.device else { return false }
        return !speechOutputs.contains { $0.id == device.id }
    }

    /// Szablon nowego powiadomienia: nazwa wyzwalacza i tokeny.
    public var defaultNotify: NotifyTemplate { NotifyTemplate(title: "{trigger}", body: "{event}: {detail}") }

    /// Zdarzenia z wierszem „osobna akcja”: zaznaczone oraz odznaczone, które wciąż mają akcję. Ta zostaje w szkicu
    /// i przechodzi walidację, więc musi być widoczna i dać się wyłączyć.
    public var ownActionEvents: [TriggerEvent] {
        draft.kind.orderedEvents.filter { draft.events.contains($0) || draft.eventActions[$0] != nil }
    }

    public func hasOwnAction(_ event: TriggerEvent) -> Bool { draft.eventActions[event] != nil }

    /// Osobna akcja zdarzenia startuje jako kopia domyślnej i zastępuje ją dla tego zdarzenia.
    public func setOwnAction(_ enabled: Bool, event: TriggerEvent) {
        draft.eventActions[event] = enabled ? (draft.defaultAction ?? TriggerAction()) : nil
    }

    private func store(_ action: TriggerAction, scope: ActionScope) {
        switch scope {
        case .all:
            // Pusta akcja domyślna to brak akcji; plik jej nie dopuszcza.
            draft.defaultAction = action.isEmpty ? nil : action
        case .event(let event):
            draft.eventActions[event] = action
        }
    }

    public static func filteredShortcuts(_ shortcuts: [ShortcutInfo], query: String) -> [ShortcutInfo] {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? shortcuts : shortcuts.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    // MARK: - „Uruchom teraz” i „Wyślij testowe”

    /// Zdarzenia, dla których jest co wykonać; „Uruchom teraz” działa na zapisanej wersji, więc pusto przy zmianach.
    public var runnableEvents: [TriggerEvent] {
        guard !hasChanges else { return [] }
        return draft.kind.orderedEvents.filter { draft.events.contains($0) && draft.action(for: $0) != nil }
    }

    /// Przykładowy szczegół w tej samej postaci, jaką poda demon.
    public var sampleDetail: String {
        switch draft.kind {
        case .vpn(let services): services.first?.name ?? "VPN"
        case .calendar: calendarPreview.first(where: \.matches)?.event.title ?? L("Przykładowe wydarzenie")
        case .app(let apps, _): apps.first?.id ?? "com.example.app"
        case .power: "ac"
        case .bluetooth(let devices): devices.first?.name ?? L("Urządzenie")
        case .window(_, let title): title.value.isEmpty ? L("Przykładowe okno") : title.value
        case .monitor(let displays): displays.first?.name ?? L("Monitor")
        case .wifi(let networks): networks.first?.name ?? L("Domowa sieć")
        case .usb(let devices): devices.first?.name ?? L("Urządzenie USB")
        case .volume(let volumes): volumes.first?.name ?? L("Dysk zewnętrzny")
        case .engf: L("Praca")
        case .messageReceived: L("Będę za 10 minut")
        case .reminder: L("Kupić mleko")
        case .clipboard(let spec): spec.includeText ? "https://example.com" : "text"
        case .camera(let cameras): cameras.first?.name ?? L("Kamera")
        case .folder(let path): path.isEmpty ? L("/Użytkownicy/ty/Folder/plik.txt") : path + L("/plik.txt")
        case .music(let spec): spec.field == .title ? L("Przykładowy utwór — Wykonawca") : L("Przykładowy utwór")
        case .audioOutput(let spec): spec.devices.first?.name ?? L("Słuchawki")
        case .displayCount(let minimum): "\(minimum)"
        case .pressure(let spec): "\(spec.level)"
        case .resource(let spec): "\(spec.threshold - 1)"
        case .place, .fileContent, .bleNearby, .intermezzo: ""
        case .sleepWake, .screenLock, .session, .lid, .appearance, .time, .lan, .focus, .sun, .audio, .hotkey,
             .activity, .mouse, .capture, .network, .idle: ""
        }
    }

    /// Powiadomienie testowe: szablon zdarzenia (albo domyślny) po rozwinięciu tokenów, a bez szablonu tekst próbny.
    public var testNotification: (title: String, body: String) {
        let event = draft.kind.orderedEvents.first(where: draft.events.contains) ?? draft.kind.orderedEvents[0]
        guard let notify = draft.action(for: event)?.notify else { return ("autoMate", L("Test powiadomień")) }
        let name = normalizedDraft.name
        return (
            TriggerInput.render(notify.title, event: event, detail: sampleDetail, trigger: name, item: sampleItem),
            TriggerInput.render(notify.body, event: event, detail: sampleDetail, trigger: name, item: sampleItem)
        )
    }

    /// Przykładowy „element” zdarzenia (token `{item}`): dla wiadomości nadawca, dla przypomnienia lista.
    var sampleItem: String? {
        if case .clipboard = draft.kind { return "Safari" }
        if case .reminder(let spec) = draft.kind { return spec.lists.first?.name ?? L("Zakupy") }
        guard case .messageReceived(let spec) = draft.kind else { return nil }
        return spec.senders.first?.name ?? "+48 500 100 200"
    }

    // MARK: - VPN

    public var vpnRows: [(row: ChoiceRow, kind: String?, state: VPNConnectionState?)] {
        guard case .vpn(let selected) = draft.kind else { return [] }
        // Demon dopasowuje po nazwie, więc zaznaczenie też.
        let names = Set(selected.map(\.name))
        let known = Set(vpnServices.map(\.name))
        let rows = vpnServices.map { service in
            (row: ChoiceRow(ref: NamedRef(id: service.id, name: service.name), isSelected: names.contains(service.name)),
             kind: Optional(service.kind.label), state: Optional(service.state))
        }
        let orphans = selected.filter { !known.contains($0.name) }.map {
            (row: ChoiceRow(ref: $0, isSelected: true, isMissing: true), kind: String?.none, state: VPNConnectionState?.none)
        }
        return rows + orphans
    }

    public func toggleVPN(_ ref: NamedRef) {
        guard case .vpn(let selected) = draft.kind else { return }
        draft.kind = .vpn(services: Self.toggled(selected, ref) { $0.name == ref.name })
    }

    // MARK: - Aplikacje i urządzenia

    public func appRows(query: String) -> [ChoiceRow] {
        guard case .app(let selected, _) = draft.kind else { return [] }
        return Self.rows(known: apps, selected: selected, query: query)
    }

    public func toggleApp(_ ref: NamedRef) {
        guard case .app(let selected, let delay) = draft.kind else { return }
        draft.kind = .app(apps: Self.toggled(selected, ref) { $0.id == ref.id }, delay: delay)
    }

    // MARK: - Schowek

    private var clipboardSpec: ClipboardSpec {
        get {
            guard case .clipboard(let spec) = draft.kind else { return ClipboardSpec() }
            return spec
        }
        set { if case .clipboard = draft.kind { draft.kind = .clipboard(newValue) } }
    }

    public var clipboardIncludesText: Bool {
        get { clipboardSpec.includeText }
        set { clipboardSpec.includeText = newValue }
    }

    /// Niezainstalowana aplikacja z listy pomijanych to nie błąd, więc wiersz nie jest oznaczony jako brakujący.
    public func ignoredAppRows(query: String) -> [ChoiceRow] {
        Self.rows(known: apps, selected: clipboardSpec.ignoredApps, query: query)
    }

    public func toggleIgnoredApp(_ ref: NamedRef) {
        clipboardSpec.ignoredApps = Self.toggled(clipboardSpec.ignoredApps, ref) { $0.id == ref.id }
    }

    public var deviceRows: [ChoiceRow] {
        guard case .bluetooth(let selected) = draft.kind else { return [] }
        return Self.rows(known: devices, selected: selected, query: "")
    }

    public func toggleDevice(_ ref: NamedRef) {
        guard case .bluetooth(let selected) = draft.kind else { return }
        draft.kind = .bluetooth(devices: Self.toggled(selected, ref) { $0.id == ref.id })
    }

    /// Znane elementy pasujące do zapytania oraz zaznaczone, których brakuje w systemie (te zawsze widać).
    static func rows(known: [NamedRef], selected: [NamedRef], query: String) -> [ChoiceRow] {
        let ids = Set(selected.map(\.id))
        let knownIDs = Set(known.map(\.id))
        let text = query.trimmingCharacters(in: .whitespaces)
        let visible = text.isEmpty ? known : known.filter { $0.name.localizedCaseInsensitiveContains(text) }
        let orphans = selected.filter { !knownIDs.contains($0.id) }
            .map { ChoiceRow(ref: $0, isSelected: true, isMissing: true) }
        return orphans + visible.map { ChoiceRow(ref: $0, isSelected: ids.contains($0.id)) }
    }

    static func toggled(_ selected: [NamedRef], _ ref: NamedRef, matching: (NamedRef) -> Bool) -> [NamedRef] {
        selected.contains(where: matching) ? selected.filter { !matching($0) } : selected + [ref]
    }

    // MARK: - Okno

    public var windowAppID: String? {
        get {
            guard case .window(let app, _) = draft.kind else { return nil }
            return app?.id
        }
        set {
            guard case .window(_, let title) = draft.kind else { return }
            draft.kind = .window(app: newValue.flatMap { id in apps.first { $0.id == id } }, title: title)
        }
    }

    public var windowPattern: TextPattern {
        get {
            guard case .window(_, let title) = draft.kind else { return TextPattern(mode: .contains, value: "") }
            return title
        }
        set {
            guard case .window(let app, _) = draft.kind else { return }
            draft.kind = .window(app: app, title: newValue)
        }
    }

    // MARK: - Wiadomość

    private var messageSpec: MessageSpec {
        get {
            guard case .messageReceived(let spec) = draft.kind else { return MessageSpec() }
            return spec
        }
        set { if case .messageReceived = draft.kind { draft.kind = .messageReceived(newValue) } }
    }

    /// „Każdy nadawca”: treść każdej wiadomości trafia do akcji. Domyślnie wyłączone, więc trzeba wybrać nadawców.
    public var messageAnySender: Bool {
        get { messageSpec.anySender }
        set { messageSpec.anySender = newValue }
    }

    public var messageTextFilterEnabled: Bool {
        get { messageSpec.text != nil }
        set { messageSpec.text = newValue ? (messageSpec.text ?? TextPattern(mode: .contains, value: "")) : nil }
    }

    public var messageTextPattern: TextPattern {
        get { messageSpec.text ?? TextPattern(mode: .contains, value: "") }
        set { if messageSpec.text != nil { messageSpec.text = newValue } }
    }

    /// Nadawca wpisany ręcznie: numer telefonu albo e-mail (bez powtórzeń; `~fragment` dodaje się przez `addNamePattern`).
    public func addMessageSender(_ text: String) {
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !messageSpec.senders.contains(where: { $0.id == id }) else { return }
        messageSpec.senders.append(NamedRef(id: id, name: id))
    }

    public func removeMessageSender(_ id: String) {
        messageSpec.senders.removeAll { $0.id == id.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: - Kalendarz

    private var calendarSpec: CalendarTriggerSpec? {
        get {
            guard case .calendar(let spec) = draft.kind else { return nil }
            return spec
        }
        set {
            if let newValue { draft.kind = .calendar(newValue) }
        }
    }

    public func isCalendarSelected(_ calendar: CalendarInfo) -> Bool {
        calendarSpec?.calendars.contains { $0.id == calendar.id } ?? false
    }

    public func toggleCalendar(_ calendar: CalendarInfo) {
        guard var spec = calendarSpec else { return }
        let ref = NamedRef(id: calendar.id, name: calendar.name)
        spec.calendars = Self.toggled(spec.calendars, ref) { $0.id == calendar.id }
        calendarSpec = spec
    }

    /// Tryb tytułu przetrwa puste pole (`title == nil` znaczy „wszystkie”).
    public var calendarTitleMode: TextPattern.Mode {
        get { calendarSpec?.title?.mode ?? pendingTitleMode }
        set {
            pendingTitleMode = newValue
            guard var spec = calendarSpec, let title = spec.title else { return }
            spec.title = TextPattern(mode: newValue, value: title.value)
            calendarSpec = spec
        }
    }

    public var calendarTitleValue: String {
        get { calendarSpec?.title?.value ?? "" }
        set {
            guard var spec = calendarSpec else { return }
            spec.title = newValue.isEmpty ? nil : TextPattern(mode: calendarTitleMode, value: newValue)
            calendarSpec = spec
        }
    }

    public var includeAllDay: Bool {
        get { calendarSpec?.includeAllDay ?? false }
        set {
            guard var spec = calendarSpec else { return }
            spec.includeAllDay = newValue
            calendarSpec = spec
        }
    }

    /// Podgląd ograniczony do zaznaczonych kalendarzy. Bez zaznaczenia widać wszystkie i dopasowanie liczy się po
    /// samym tytule; zapisać się tak nie da, bo walidacja wymaga co najmniej jednego kalendarza.
    public var visiblePreview: [(event: CalendarEvent, matches: Bool)] {
        guard let selected = calendarSpec?.calendars, !selected.isEmpty else { return calendarPreview }
        let ids = Set(selected.map(\.id))
        return calendarPreview.filter { item in
            ids.contains(item.event.calendarID ?? "") || ids.contains(item.event.calendar)
        }
    }

    /// „Pasuje 2 z 4”
    public var matchSummary: String {
        let visible = visiblePreview
        return L("Pasuje \(visible.filter(\.matches).count) z \(visible.count)")
    }

    public func colorHex(forEvent event: CalendarEvent) -> String? {
        calendars.first { $0.id == event.calendarID || $0.name == event.calendar }?.colorHex
    }

    public func whenText(_ date: Date) -> String { WhenText.format(date, now: currentDate) }

    private static func minutes(_ duration: Duration) -> Int {
        Int((Double(duration.components.seconds) / 60).rounded())
    }
}
