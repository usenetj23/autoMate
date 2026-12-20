import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct TriggerEditorModelTests {
    private let day = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 9))!
    private var now: Date { Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: day)! }

    private func vpnTrigger(name: String = "Nowy", events: Set<TriggerEvent> = [.connected]) -> Trigger {
        Trigger(name: name, kind: .vpn(services: [NamedRef(id: "v1", name: "Firma")]), events: events)
    }

    private func calendarTrigger(
        title: TextPattern? = nil, startOffset: Duration = .zero, events: Set<TriggerEvent> = [.started]
    ) -> Trigger {
        Trigger(
            name: "Kal",
            kind: .calendar(CalendarTriggerSpec(calendars: [], title: title, startOffset: startOffset)),
            events: events)
    }

    private func model(_ trigger: Trigger, catalog: FakeCatalog = FakeCatalog(), names: Set<String> = []) -> TriggerEditorModel {
        TriggerEditorModel(draft: trigger, existingNames: names, catalog: catalog, now: { now })
    }

    // MARK: walidacja

    @Test func validationRequiresNameUniqueAndEvent() {
        #expect(model(vpnTrigger()).validationErrors.isEmpty)
        #expect(model(vpnTrigger(name: "  ")).validationErrors == ["Nazwa nie może być pusta."])
        #expect(model(vpnTrigger(name: "Zajęta"), names: ["Zajęta"]).validationErrors == ["Nazwa „Zajęta” jest już zajęta."])
        #expect(model(vpnTrigger(events: [])).validationErrors == ["Wybierz co najmniej jedno zdarzenie."])
    }

    // MARK: podgląd

    private func previewModel(_ trigger: Trigger) async -> TriggerEditorModel {
        var catalog = FakeCatalog()
        catalog.eventList = .success(FakeCatalog.mockupEvents(day: day))
        let m = model(trigger, catalog: catalog)
        await m.load()
        return m
    }

    @Test func previewMatchesDaemonLogic() async {
        let m = await previewModel(calendarTrigger(title: TextPattern(mode: .prefix, value: "Praca")))
        let preview = m.calendarPreview
        #expect(preview.count == 4)
        #expect(preview.filter(\.matches).map(\.event.id).sorted() == ["1", "3"])
    }

    @Test func adoptTitleSetsEquals() async {
        let m = await previewModel(calendarTrigger())
        m.adoptTitle(from: FakeCatalog.mockupEvents(day: day)[1])
        guard case .calendar(let spec) = m.draft.kind else { Issue.record("zły rodzaj"); return }
        #expect(spec.title == TextPattern(mode: .equals, value: "Daily standup"))
        #expect(m.calendarPreview.filter(\.matches).map(\.event.id) == ["2"])
    }

    @Test func nextFireWithNegativeOffset() async {
        let m = await previewModel(calendarTrigger(
            title: TextPattern(mode: .contains, value: "audyt"), startOffset: .seconds(-300)))
        let expected = Calendar.current.date(bySettingHour: 17, minute: 25, second: 0, of: day)!
        #expect(m.nextFire == expected)
    }

    @Test func nextFireUsesEndOffsetAndSkipsPast() async {
        var trigger = calendarTrigger(events: [.ended])
        trigger.kind = .calendar(CalendarTriggerSpec(calendars: [], endOffset: .seconds(60)))
        let m = model(trigger, catalog: {
            var c = FakeCatalog(); c.eventList = .success(FakeCatalog.mockupEvents(day: day)); return c
        }())
        await m.load()
        // „Teraz” 6:00, najbliższy koniec to 10:00 + 1 min.
        #expect(m.nextFire == Calendar.current.date(bySettingHour: 10, minute: 1, second: 0, of: day))
    }

    // MARK: odwołania i błędy

    @Test func missingVPNReported() async {
        var catalog = FakeCatalog()
        catalog.vpn = [VPNServiceStatus(id: "v1", name: "Firma", kind: .wireguard, state: .disconnected, interface: nil)]
        let trigger = Trigger(name: "T", kind: .vpn(services: [NamedRef(id: "x", name: "Stary")]), events: [.connected])
        let m = model(trigger, catalog: catalog)
        #expect(m.missingReferences.isEmpty)  // przed wczytaniem nic nie wiadomo
        await m.load()
        #expect(m.missingReferences == ["VPN „Stary” nie istnieje w systemie"])
    }

    @Test func missingShortcutReported() async {
        var catalog = FakeCatalog()
        catalog.shortcutList = .success([ShortcutInfo(name: "Jest", id: "1")])
        catalog.vpn = [VPNServiceStatus(id: "v1", name: "Firma", kind: .wireguard, state: .disconnected, interface: nil)]
        var trigger = vpnTrigger()
        trigger.defaultAction = TriggerAction(shortcut: ShortcutRef(name: "Jest"))
        trigger.eventActions = [.connected: TriggerAction(shortcut: ShortcutRef(name: "Zniknął"))]
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.missingReferences == ["Skrót „Zniknął” nie istnieje w systemie"])
    }

    @Test func missingDeviceReported() async {
        var catalog = FakeCatalog()
        catalog.devices = [NamedRef(id: "AA", name: "Mysz")]
        let trigger = Trigger(
            name: "T", kind: .bluetooth(devices: [NamedRef(id: "AA", name: "Mysz"), NamedRef(id: "BB", name: "Klawiatura")]),
            events: [.connected])
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.missingReferences == ["Urządzenie „Klawiatura” nie istnieje w systemie"])
    }

    @Test func failingCatalogDoesNotBreakLoad() async {
        var catalog = FakeCatalog()
        catalog.shortcutList = .failure(FakeCatalogError())
        catalog.calendarList = .failure(SourceError.denied(.calendars))
        var trigger = calendarTrigger()
        trigger.defaultAction = TriggerAction(shortcut: ShortcutRef(name: "S"))
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.loadError[.shortcuts] != nil)
        #expect(m.loadError[.calendars] != nil)
        #expect(m.calendarsDenied)
        // Lista skrótów się nie wczytała, więc nie twierdzimy, że skrót zniknął.
        #expect(m.missingReferences.isEmpty)
    }

    @Test func eventsDeniedSetsFlag() async {
        var catalog = FakeCatalog()
        catalog.eventList = .failure(SourceError.denied(.calendars))
        let m = model(calendarTrigger(), catalog: catalog)
        await m.load()
        #expect(m.calendarsDenied)
        #expect(m.calendarPreview.isEmpty)
    }

    // MARK: poprawki (runda 1)

    private func vpnStatus(id: String, name: String) -> VPNServiceStatus {
        VPNServiceStatus(id: id, name: name, kind: .wireguard, state: .disconnected, interface: nil)
    }

    @Test func vpnRenamedSameIdReported() async {
        var catalog = FakeCatalog()
        catalog.vpn = [vpnStatus(id: "x", name: "Nowa nazwa")]
        let trigger = Trigger(name: "T", kind: .vpn(services: [NamedRef(id: "x", name: "Stara")]), events: [.connected])
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.missingReferences == ["VPN „Stara” nie istnieje w systemie"])
    }

    @Test func vpnRecreatedSameNameNotReported() async {
        var catalog = FakeCatalog()
        catalog.vpn = [vpnStatus(id: "new-id", name: "Firma")]
        let trigger = Trigger(name: "T", kind: .vpn(services: [NamedRef(id: "old-id", name: "Firma")]), events: [.connected])
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.missingReferences.isEmpty)
    }

    @Test func loadFetchesOnlyListsForKind() async {
        let ref = NamedRef(id: "x", name: "X")
        let cases: [(TriggerKind, Set<String>)] = [
            (.vpn(services: [ref]), ["vpn", "shortcuts"]),
            (.calendar(CalendarTriggerSpec(calendars: [ref])), ["calendars", "events", "shortcuts"]),
            (.app(apps: [ref], delay: .zero), ["apps", "shortcuts"]),
            (.bluetooth(devices: [ref]), ["devices", "shortcuts"]),
            (.power(batteryThreshold: nil), ["shortcuts"]),
            (.window(app: nil, title: TextPattern(mode: .contains, value: "a")), ["apps", "shortcuts"]),
        ]
        for (kind, expected) in cases {
            let catalog = FakeCatalog()
            let m = model(Trigger(name: "T", kind: kind, events: []), catalog: catalog)
            await m.load()
            #expect(catalog.log.calls == expected, "\(kind.typeName)")
        }
    }

    @Test func nonDeniedCalendarErrorGoesToLoadError() async {
        var catalog = FakeCatalog()
        catalog.calendarList = .failure(FakeCatalogError())
        let m = model(calendarTrigger(), catalog: catalog)
        await m.load()
        #expect(m.loadError[.calendars] != nil)
        #expect(!m.calendarsDenied)
    }

    @Test func failingVPNListDoesNotReportMissing() async {
        var catalog = FakeCatalog()
        catalog.vpnFailure = FakeCatalogError()
        let trigger = Trigger(name: "T", kind: .vpn(services: [NamedRef(id: "x", name: "Firma")]), events: [.connected])
        let m = model(trigger, catalog: catalog)
        await m.load()
        #expect(m.loadError[.vpn] != nil)
        #expect(m.missingReferences.isEmpty)
    }
}
