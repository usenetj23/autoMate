import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct TriggerEditorFieldsTests {
    private func editor(_ kind: TriggerKind, catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        TriggerEditorModel(
            draft: Trigger(name: "T", kind: kind, events: kind.allowedEvents), existingNames: [], catalog: catalog)
    }

    private func shortcut(_ name: String, id: String? = nil) -> TriggerAction {
        TriggerAction(shortcut: ShortcutRef(name: name, id: id))
    }

    // MARK: pola wspólne

    @Test func normalizedDraftTrimsNameAndDropsBlankGroup() {
        let model = editor(.power(batteryThreshold: nil))
        model.draft.name = "  Nazwa "
        model.groupText = "  "
        #expect(model.normalizedDraft.name == "Nazwa")
        #expect(model.normalizedDraft.group == nil)
    }

    @Test func nameConflictIgnoresSurroundingSpaces() {
        let model = TriggerEditorModel(
            draft: Trigger(name: "Zajęta ", kind: .power(batteryThreshold: nil), events: [.acAdapterConnected]),
            existingNames: ["Zajęta"], catalog: FakeCatalog())
        #expect(model.validationErrors.contains { $0.contains("zajęta") })
    }

    @Test func negativeCooldownIsRejected() {
        let model = editor(.power(batteryThreshold: nil))
        model.setNumericText("-5", for: .cooldown)
        #expect(model.draft.cooldown == .zero)
        #expect(!model.validationErrors.isEmpty)
        model.setNumericText("30", for: .cooldown)
        #expect(model.draft.cooldown == .seconds(30))
    }

    @Test func hasChangesFollowsSaves() {
        let model = editor(.power(batteryThreshold: nil))
        #expect(!model.hasChanges)
        model.draft.name = "Inna"
        #expect(model.hasChanges)
        model.markSaved()
        #expect(!model.hasChanges)
    }

    @Test func newDraftCountsAsChangedUntilSaved() {
        let model = TriggerEditorModel(
            draft: Trigger(name: "T", kind: .power(batteryThreshold: nil), events: []), existingNames: [],
            catalog: FakeCatalog(), isNew: true)
        #expect(model.hasChanges)
        model.markSaved()
        #expect(!model.hasChanges)
    }

    @Test func inputWordsFollowSelectedEvents() {
        let model = editor(.vpn(services: []))
        #expect(model.inputWords == ["connected", "disconnected"])
        model.draft.events = [.disconnected]
        #expect(model.inputWords == ["disconnected"])
        model.draft.events = []
        #expect(model.inputWords == ["connected", "disconnected"])
    }

    // MARK: akcje

    @Test func clearingBothPartsRemovesDefaultAction() {
        let model = editor(.vpn(services: []))
        model.setShortcut(ShortcutInfo(name: "S", id: "1"), scope: .all)
        #expect(model.draft.defaultAction?.shortcut == ShortcutRef(name: "S", id: "1"))
        model.setShortcut(nil, scope: .all)
        #expect(model.draft.defaultAction == nil)
    }

    @Test func ownActionStartsAsCopyAndOverridesDefault() {
        let model = editor(.vpn(services: []))
        model.draft.defaultAction = shortcut("Domyślny")
        model.setOwnAction(true, event: .disconnected)
        model.setShortcut(ShortcutInfo(name: "Inny", id: nil), scope: .event(.disconnected))
        #expect(model.draft.action(for: .disconnected)?.shortcut?.name == "Inny")
        #expect(model.draft.action(for: .connected)?.shortcut?.name == "Domyślny")
        model.setOwnAction(false, event: .disconnected)
        #expect(model.draft.action(for: .disconnected)?.shortcut?.name == "Domyślny")
    }

    @Test func warningWhenSelectedEventHasNoAction() {
        let model = editor(.vpn(services: []))
        #expect(model.missingActionWarning != nil)
        model.draft.defaultAction = shortcut("S")
        #expect(model.missingActionWarning == nil)
    }

    @Test func runnableEventsNeedActionAndSavedDraft() {
        let model = editor(.vpn(services: []))
        #expect(model.runnableEvents.isEmpty)
        model.draft.defaultAction = shortcut("S")
        #expect(model.runnableEvents.isEmpty)     // zmiana niezapisana
        model.markSaved()
        #expect(model.runnableEvents == [.connected, .disconnected])
    }

    @Test func testNotificationRendersTokens() {
        let model = editor(.vpn(services: [NamedRef(id: "v", name: "Firma")]))
        #expect(model.testNotification.body == "Test powiadomień")
        model.setNotify(NotifyTemplate(title: "{trigger}", body: "{detail} {event}"), scope: .all)
        #expect(model.testNotification.title == "T")
        #expect(model.testNotification.body == "Firma connected")
    }

    @Test func filteredShortcutsIgnoresCase() {
        let list = [ShortcutInfo(name: "Tryb PRACA", id: nil), ShortcutInfo(name: "Dom", id: nil)]
        #expect(TriggerEditorModel.filteredShortcuts(list, query: " praca").map(\.name) == ["Tryb PRACA"])
        #expect(TriggerEditorModel.filteredShortcuts(list, query: "").count == 2)
    }

    // MARK: przemianowane skróty

    @Test func renamedShortcutIsOfferedForRelink() async {
        var catalog = FakeCatalog()
        catalog.shortcutList = .success([ShortcutInfo(name: "Nowa nazwa", id: "abc")])
        let model = editor(.vpn(services: []), catalog: catalog)
        model.draft.defaultAction = shortcut("Stara nazwa", id: "abc")
        await model.load()
        #expect(model.renamedShortcuts.map(\.new) == ["Nowa nazwa"])
        model.relinkRenamedShortcuts()
        #expect(model.draft.defaultAction?.shortcut == ShortcutRef(name: "Nowa nazwa", id: "abc"))
        #expect(model.renamedShortcuts.isEmpty)
    }

    @Test func refreshShortcutsReplacesList() async {
        var catalog = FakeCatalog()
        catalog.shortcutList = .success([ShortcutInfo(name: "S", id: nil)])
        let model = editor(.power(batteryThreshold: nil), catalog: catalog)
        await model.refreshShortcuts()
        #expect(model.shortcuts.map(\.name) == ["S"])
    }

    // MARK: rodzaje

    @Test func vpnRowsSelectByNameAndKeepMissing() async {
        var catalog = FakeCatalog()
        catalog.vpn = [VPNServiceStatus(id: "1", name: "Firma", kind: .l2tp, state: .connected, interface: nil)]
        let model = editor(.vpn(services: [NamedRef(id: "stare", name: "Firma"), NamedRef(id: "x", name: "Znikły")]), catalog: catalog)
        await model.load()
        let rows = model.vpnRows
        #expect(rows.map(\.row.ref.name) == ["Firma", "Znikły"])
        #expect(rows[0].row.isSelected)
        #expect(rows[0].state == .connected)
        #expect(rows[1].row.isMissing)
        model.toggleVPN(rows[0].row.ref)
        guard case .vpn(let services) = model.draft.kind else { Issue.record("rodzaj"); return }
        #expect(services.map(\.name) == ["Znikły"])
    }

    @Test func appRowsFilterButKeepMissingSelected() async {
        var catalog = FakeCatalog()
        catalog.apps = [NamedRef(id: "a", name: "Xcode"), NamedRef(id: "b", name: "Safari")]
        let model = editor(.app(apps: [NamedRef(id: "z", name: "Stara")], delay: .zero), catalog: catalog)
        await model.load()
        #expect(model.appRows(query: "xco").map(\.ref.name) == ["Stara", "Xcode"])
        model.toggleApp(NamedRef(id: "a", name: "Xcode"))
        #expect(model.appRows(query: "xco").last?.isSelected == true)
        model.setNumericText("3", for: .appDelay)
        #expect(model.numericText(.appDelay) == "3")
    }

    @Test func deviceTogglingUsesAddress() {
        let model = editor(.bluetooth(devices: []))
        model.toggleDevice(NamedRef(id: "aa", name: "Mysz"))
        model.toggleDevice(NamedRef(id: "bb", name: "Mysz"))
        model.toggleDevice(NamedRef(id: "aa", name: "Mysz"))
        #expect(model.draft.kind == .bluetooth(devices: [NamedRef(id: "bb", name: "Mysz")]))
    }

    @Test func windowFieldsWriteKind() async {
        var catalog = FakeCatalog()
        catalog.apps = [NamedRef(id: "a", name: "Terminal")]
        let model = editor(.window(app: nil, title: TextPattern(mode: .contains, value: "")), catalog: catalog)
        await model.load()
        model.windowAppID = "a"
        model.windowPattern.mode = .regex
        model.windowPattern.value = "ssh"
        #expect(model.draft.kind == .window(
            app: NamedRef(id: "a", name: "Terminal"), title: TextPattern(mode: .regex, value: "ssh")))
        model.windowAppID = nil
        #expect(model.windowAppID == nil)
    }

    @Test func deniedPermissionComesFromCatalog() async {
        var catalog = FakeCatalog()
        catalog.denied = [.accessibility, .bluetooth]
        let window = editor(.window(app: nil, title: TextPattern(mode: .contains, value: "x")), catalog: catalog)
        await window.load()
        #expect(window.deniedPermission == .accessibility)
        let bluetooth = editor(.bluetooth(devices: []), catalog: catalog)
        await bluetooth.load()
        #expect(bluetooth.deniedPermission == .bluetooth)
        let vpn = editor(.vpn(services: []), catalog: catalog)
        await vpn.load()
        #expect(vpn.deniedPermission == nil)
    }

    @Test func settingsURLsUseExpectedAnchors() {
        let prefix = "x-apple.systempreferences:com.apple.preference.security?"
        #expect(Permission.calendars.settingsURL?.absoluteString == prefix + "Privacy_Calendars")
        #expect(Permission.accessibility.settingsURL?.absoluteString == prefix + "Privacy_Accessibility")
        #expect(Permission.bluetooth.settingsURL?.absoluteString == prefix + "Privacy_Bluetooth")
    }

    // MARK: kalendarz

    private let calendar = CalendarInfo(id: "c1", name: "Praca", source: "Exchange")
    private let day = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 6))!

    private func event(_ id: String, _ title: String, calendarID: String, hour: Int) -> CalendarEvent {
        let start = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        return CalendarEvent(
            id: id, title: title, start: start, end: start.addingTimeInterval(1800), calendar: calendarID, calendarID: calendarID)
    }

    @Test func titleModeSurvivesEmptyValue() {
        let model = editor(.calendar(CalendarTriggerSpec(calendars: [])))
        model.calendarTitleMode = .prefix
        #expect(model.calendarTitleValue == "")
        model.calendarTitleValue = "Praca"
        guard case .calendar(let spec) = model.draft.kind else { Issue.record("rodzaj"); return }
        #expect(spec.title == TextPattern(mode: .prefix, value: "Praca"))
        model.calendarTitleValue = ""
        guard case .calendar(let cleared) = model.draft.kind else { Issue.record("rodzaj"); return }
        #expect(cleared.title == nil)
        #expect(model.calendarTitleMode == .prefix)
    }

    @Test func offsetsAreMinutesAndMayBeNegative() {
        let model = editor(.calendar(CalendarTriggerSpec(calendars: [])))
        model.setNumericText("-5", for: .startOffset)
        model.setNumericText("10", for: .endOffset)
        guard case .calendar(let spec) = model.draft.kind else { Issue.record("rodzaj"); return }
        #expect(spec.startOffset == .seconds(-300))
        #expect(spec.endOffset == .seconds(600))
        #expect(model.numericText(.startOffset) == "-5")
    }

    @Test func previewLimitedToSelectedCalendarsAndCounted() async {
        var catalog = FakeCatalog()
        catalog.calendarList = .success([calendar])
        catalog.eventList = .success([
            event("1", "Praca — audyt", calendarID: "c1", hour: 9),
            event("2", "Standup", calendarID: "c1", hour: 10),
            event("3", "Praca w domu", calendarID: "inny", hour: 11),
        ])
        let model = TriggerEditorModel(
            draft: Trigger(name: "K", kind: .calendar(CalendarTriggerSpec(calendars: [])), events: [.started]),
            existingNames: [], catalog: catalog, now: { day })
        await model.load()
        #expect(model.visiblePreview.count == 3)
        model.toggleCalendar(calendar)
        #expect(model.isCalendarSelected(calendar))
        model.calendarTitleMode = .prefix
        model.calendarTitleValue = "Praca"
        #expect(model.visiblePreview.map(\.event.id) == ["1", "2"])
        #expect(model.matchSummary == "Pasuje 1 z 2")
        #expect(model.sampleDetail == "Praca — audyt")
    }

    /// Wystąpienia jednej serii mają to samo `id`: podgląd rozróżnia je po początku.
    @Test func previewTellsOccurrencesApart() async throws {
        let first = event("seria", "Praca", calendarID: "c1", hour: 9)
        let moved = event("seria", "Inny tytuł", calendarID: "c1", hour: 10)
        var catalog = FakeCatalog()
        catalog.eventList = .success([first, moved])
        let spec = CalendarTriggerSpec(calendars: [], title: TextPattern(mode: .equals, value: "Praca"))
        let model = TriggerEditorModel(
            draft: Trigger(name: "K", kind: .calendar(spec), events: [.started]),
            existingNames: [], catalog: catalog, now: { day })
        await model.refreshPreview()
        let items = model.visiblePreview
        #expect(Set(items.map(\.event.occurrenceID)).count == 2)
        #expect(items.map(\.matches) == [true, false])
    }

    /// „Najbliższe” liczy ta sama funkcja co demon: przesunięcia bez okna nie obiecują odpalenia.
    @Test func nextFireSkipsEmptyWindowAndWarns() async throws {
        let ev = event("1", "Praca", calendarID: "c1", hour: 9)     // 30 min
        var catalog = FakeCatalog()
        catalog.eventList = .success([ev])
        func model(start: Duration, end: Duration = .zero) async -> TriggerEditorModel {
            let spec = CalendarTriggerSpec(calendars: [], startOffset: start, endOffset: end)
            let model = TriggerEditorModel(
                draft: Trigger(name: "K", kind: .calendar(spec), events: [.started, .ended]),
                existingNames: [], catalog: catalog, now: { day })
            await model.refreshPreview()
            return model
        }
        let ok = await model(start: .seconds(-300))
        #expect(ok.nextFire == ev.start.addingTimeInterval(-300))
        #expect(ok.emptyWindowWarning == nil)

        let crossed = await model(start: .seconds(3600))
        #expect(crossed.nextFire == nil)
        #expect(crossed.emptyWindowWarning?.contains("1") == true)
    }

    // MARK: nowy wyzwalacz

    @Test func newDraftDefaults() throws {
        let draft = try #require(Trigger.newDraft(kindID: "vpn", existingNames: ["VPN", "VPN 2"]))
        #expect(draft.name == "VPN 3")
        #expect(draft.enabled)
        #expect(draft.runWhenLocked)
        #expect(draft.includeDetail)
        #expect(draft.cooldown == .zero)
        #expect(draft.events == [.connected, .disconnected])
    }

    @Test func newPowerDraftDoesNotPreselectBatteryEvents() throws {
        let draft = try #require(Trigger.newDraft(kindID: "power", existingNames: []))
        #expect(draft.events == [.acAdapterConnected, .acAdapterDisconnected])
        #expect(TriggerValidation.problems(draft, existingNames: []).isEmpty)
    }

    @Test func everyAvailableTileHasADraftAndOthersDoNot() {
        for info in TriggerKindInfo.all {
            #expect((Trigger.newDraft(kindID: info.id, existingNames: []) != nil) == info.isAvailable)
        }
    }
}

@Suite struct WhenTextTests {
    private let calendar = Calendar.current
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 12))! }

    private func at(day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test func relativeDays() {
        #expect(WhenText.format(at(day: 5, hour: 17, minute: 30), now: now) == "dziś 17:30")
        #expect(WhenText.format(at(day: 6, hour: 9), now: now) == "jutro 09:00")
        #expect(WhenText.format(at(day: 4, hour: 8), now: now) == "wczoraj 08:00")
    }

    @Test func lastRunLine() {
        let run = TriggerRun(triggerID: UUID(), event: .connected, detail: nil, at: at(day: 5, hour: 10), outcome: .ok)
        #expect(WhenText.lastRun(run, now: now) == "ostatnio: dziś 10:00 · Połączenie")
    }

    @Test func durations() {
        #expect(WhenText.duration(from: now, to: now.addingTimeInterval(45 * 60)) == "45 min")
        #expect(WhenText.duration(from: now, to: now.addingTimeInterval(2 * 3600)) == "2 h")
        #expect(WhenText.duration(from: now, to: now.addingTimeInterval(90 * 60)) == "1 h 30 min")
    }
}

@MainActor @Suite struct SystemKindEditorTests {
    private func editor(_ id: String, catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: catalog)
    }

    @Test func everyNewKindHasAValidDraftWithAllEventsSelected() {
        for id in ["sleepWake", "screenLock", "session", "lid", "appearance", "monitor", "time"] {
            let draft = Trigger.newDraft(kindID: id, existingNames: [])
            #expect(draft != nil, "\(id)")
            #expect(draft?.events == draft?.allowedEvents, "\(id)")
            #expect(draft?.kind.typeName == id)
        }
    }

    @Test func draftsGetUniqueNamesFromKindTitle() {
        #expect(Trigger.newDraft(kindID: "lid", existingNames: ["Klapa"])?.name == "Klapa 2")
    }

    @Test func timeUnitChangeMovesEventAndOwnAction() {
        let model = editor("time")
        model.draft.eventActions[.day] = TriggerAction(shortcut: ShortcutRef(name: "S"))
        model.timeUnit = .hours
        #expect(model.draft.events == [.hour])
        #expect(model.draft.eventActions[.hour]?.shortcut?.name == "S")
        #expect(model.draft.eventActions[.day] == nil)
        #expect(model.validationErrors.filter { $0.contains("niedozwolone") }.isEmpty)
    }

    @Test func timeEveryAndMinuteFieldsParseOnEveryKeystroke() {
        let model = editor("time")
        model.timeUnit = .minutes
        model.setNumericText("15", for: .timeEvery)
        guard case .time(let schedule) = model.draft.kind else { Issue.record("zły rodzaj"); return }
        #expect(schedule.every == 15)
        model.setNumericText("0", for: .timeEvery)
        #expect(model.validationErrors.contains { $0.contains("N musi mieścić się") })
        model.setNumericText("abc", for: .timeEvery)
        #expect(model.validationErrors.contains { $0.contains("liczby całkowitej") })
        model.setNumericText("61", for: .timeMinute)
        #expect(model.validationErrors.contains { $0.contains("poza zakresem") })
    }

    @Test func weekdaysToggleAndEmptySelectionBlocksSaving() {
        let model = editor("time")
        for day in 1...7 { model.toggleWeekday(day) }
        #expect(!model.isWeekdaySelected(3))
        #expect(model.validationErrors.contains { $0.contains("dzień tygodnia") })
        model.toggleWeekday(3)
        #expect(model.isWeekdaySelected(3))
        #expect(!model.validationErrors.contains { $0.contains("dzień tygodnia") })
    }

    @Test func weeklyKeepsExactlyOneWeekday() {
        let model = editor("time")
        model.timeUnit = .weekly
        let selected = (1...7).filter(model.isWeekdaySelected)
        #expect(selected.count == 1)
        model.toggleWeekday(selected[0] == 5 ? 6 : 5)
        #expect((1...7).filter(model.isWeekdaySelected) == [selected[0] == 5 ? 6 : 5])
        model.toggleWeekday(selected[0] == 5 ? 6 : 5)
        #expect((1...7).filter(model.isWeekdaySelected).count == 1, "kliknięcie wybranego dnia go nie odznacza")
    }

    @Test func weeklyKeepsTheOnlySelectedDayAndDailyCanAddMore() {
        let model = editor("time")
        for day in 1...7 where day != 3 { model.toggleWeekday(day) }
        model.timeUnit = .weekly
        #expect((1...7).filter(model.isWeekdaySelected) == [3])
        model.timeUnit = .daily
        model.toggleWeekday(4)
        #expect((1...7).filter(model.isWeekdaySelected) == [3, 4])
    }

    @Test func betweenToggleKeepsRangeAndConvertsTimes() {
        let model = editor("time")
        #expect(!model.hasBetween)
        model.hasBetween = true
        guard case .time(let schedule) = model.draft.kind else { Issue.record("zły rodzaj"); return }
        #expect(schedule.between == .init(fromMinutes: 9 * 60, toMinutes: 17 * 60))
        let cal = Calendar.current
        model.betweenTo = cal.date(bySettingHour: 18, minute: 45, second: 0, of: Date())!
        guard case .time(let after) = model.draft.kind else { return }
        #expect(after.between?.toMinutes == 18 * 60 + 45)
        model.hasBetween = false
        guard case .time(let off) = model.draft.kind else { return }
        #expect(off.between == nil)
    }

    @Test func nextTimeFireUsesTheDaemonSchedule() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 7, minute: 0))!
        let model = TriggerEditorModel(
            draft: Trigger.newDraft(kindID: "time", existingNames: [])!, existingNames: [], catalog: FakeCatalog(), now: { now })
        let next = model.nextTimeFire
        #expect(next == calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 8, minute: 0)))
        #expect(model.nextTimeFireText.hasPrefix("Najbliższe odpalenie: dziś"))
    }

    @Test func monitorRowsShowConnectedAndOfflineSelected() async {
        var catalog = FakeCatalog()
        catalog.monitorList = [NamedRef(id: "A", name: "LG")]
        let model = editor("monitor", catalog: catalog)
        model.draft.kind = .monitor(displays: [NamedRef(id: "B", name: "Dell")])
        await model.load()
        let rows = model.monitorRows
        #expect(rows.map(\.ref.id) == ["B", "A"])
        #expect(rows.first?.isSelected == true)
        #expect(rows.first?.isMissing == false)          // odłączony monitor to nie „brakujący element”
        #expect(model.isMonitorConnected(NamedRef(id: "A", name: "LG")))
        #expect(!model.isMonitorConnected(NamedRef(id: "B", name: "Dell")))
        model.toggleMonitor(NamedRef(id: "A", name: "LG"))
        #expect(model.draft.kind == .monitor(displays: [NamedRef(id: "B", name: "Dell"), NamedRef(id: "A", name: "LG")]))
    }

    @Test func loadingParameterlessKindsTouchesNoCatalogListExceptShortcuts() async {
        for id in ["sleepWake", "screenLock", "session", "lid", "appearance", "time"] {
            let catalog = FakeCatalog()
            let model = editor(id, catalog: catalog)
            await model.load()
            #expect(catalog.log.calls == ["shortcuts"], "\(id)")
        }
        let catalog = FakeCatalog()
        await editor("monitor", catalog: catalog).load()
        #expect(catalog.log.calls == ["shortcuts", "monitors"])
    }

    @Test func detailIsHiddenForKindsWithoutOne() {
        for id in ["sleepWake", "screenLock", "session", "lid", "appearance", "time"] {
            #expect(!editor(id).draft.kind.hasDetail, "\(id)")
        }
        #expect(editor("monitor").draft.kind.hasDetail)
    }

    @Test func inputWordsFollowSelectedEvents() {
        let model = editor("sleepWake")
        #expect(model.inputWords == ["sleep", "wake"])
        model.draft.events = [.wake]
        #expect(model.inputWords == ["wake"])
        #expect(editor("time").inputWords == ["day"])
    }

    @Test func everyEventHasAPolishLabel() {
        for event in TriggerEvent.allCases { #expect(!event.label.isEmpty) }
    }
}
