import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct TriggerListModelTests {
    private struct SaveFailure: LocalizedError { var errorDescription: String? { "dysk pełny" } }

    private func vpn(_ name: String, group: String? = nil) -> Trigger {
        Trigger(name: name, group: group, kind: .vpn(services: [NamedRef(id: "v", name: "V")]), events: [.connected])
    }

    private func power(_ name: String) -> Trigger {
        Trigger(name: name, kind: .power(batteryThreshold: nil), events: [.acAdapterConnected])
    }

    @Test func sectionsGroupByGroupThenKind() {
        let model = TriggerListModel(
            triggers: [vpn("B", group: "Praca"), vpn("A", group: "Praca"), power("Zasilacz"), vpn("Luzem")],
            save: { _ in })
        let sections = model.sections
        #expect(sections.map(\.title) == ["Praca", "VPN", "Zasilanie"])
        #expect(sections[0].triggers.map(\.name) == ["A", "B"])
        #expect(sections[1].triggers.map(\.name) == ["Luzem"])
    }

    @Test func emptyGroupFallsBackToKindSection() {
        let model = TriggerListModel(triggers: [vpn("A", group: "")], save: { _ in })
        #expect(model.sections.map(\.title) == ["VPN"])
    }

    @Test func searchFiltersByName() {
        let model = TriggerListModel(triggers: [vpn("Praca VPN"), vpn("Dom"), power("PRACA zasilanie")], save: { _ in })
        model.searchText = "praca"
        #expect(model.sections.flatMap(\.triggers).map(\.name).sorted() == ["PRACA zasilanie", "Praca VPN"])
        model.searchText = "zzz"
        #expect(model.sections.isEmpty)
    }

    @Test func toggleSavesAndFlipsEnabled() throws {
        var saved: [[Trigger]] = []
        let item = vpn("A")
        let model = TriggerListModel(triggers: [item], save: { saved.append($0) })
        try model.toggle(item)
        #expect(model.triggers[0].enabled == false)
        #expect(saved.last?[0].enabled == false)
        #expect(model.saveError == nil)
    }

    @Test func upsertAddsAndReplaces() throws {
        let model = TriggerListModel(triggers: [], save: { _ in })
        var item = vpn("A")
        try model.upsert(item)
        item.name = "A2"
        try model.upsert(item)
        #expect(model.triggers.map(\.name) == ["A2"])
        try model.delete(item)
        #expect(model.triggers.isEmpty)
    }

    @Test func saveErrorSurfaced() {
        let item = vpn("A")
        let model = TriggerListModel(triggers: [item], save: { _ in throw SaveFailure() })
        #expect(throws: SaveFailure.self) { try model.toggle(item) }
        #expect(model.saveError?.contains("dysk pełny") == true)
        #expect(model.triggers == [item])
    }

    @Test func sourceProblemNamesMissingPermission() {
        let window = Trigger(
            name: "Okno", kind: .window(app: nil, title: TextPattern(mode: .contains, value: "x")), events: [.matched])
        let model = TriggerListModel(triggers: [window, vpn("A")], save: { _ in })
        #expect(model.sourceProblem(for: window) == nil)         // statusów jeszcze nie ma

        model.sourceStatuses = ["window": "denied:accessibility", "vpn": "active"]
        #expect(model.sourceProblem(for: window) == "Brak zgody: Dostępność")
        #expect(model.sourceProblem(for: vpn("A")) == nil)       // inne źródło działa

        model.sourceStatuses["window"] = "active"
        #expect(model.sourceProblem(for: window) == nil)
    }

    @Test func sourceProblemTexts() {
        let calendar = Trigger(name: "K", kind: .calendar(CalendarTriggerSpec(calendars: [])), events: [.started])
        let model = TriggerListModel(triggers: [calendar], save: { _ in })
        model.sourceStatuses = ["calendar": "unavailable:oczekiwanie na zgodę"]
        #expect(model.sourceProblem(for: calendar) == "Czeka na zgodę")
        model.sourceStatuses = ["calendar": "denied:calendars"]
        #expect(model.sourceProblem(for: calendar) == "Brak zgody: Kalendarze")
        model.sourceStatuses = ["calendar": "unavailable:awaria"]
        #expect(model.sourceProblem(for: calendar) == "Niedostępne: awaria")
        model.sourceStatuses = ["calendar": "idle"]
        #expect(model.sourceProblem(for: calendar) == nil)
    }

    @Test func disabledTriggerHasNoSourceProblem() {
        var window = Trigger(
            name: "Okno", kind: .window(app: nil, title: TextPattern(mode: .contains, value: "x")), events: [.matched])
        window.enabled = false
        let model = TriggerListModel(triggers: [window], save: { _ in })
        model.sourceStatuses = ["window": "denied:accessibility"]
        #expect(model.sourceProblem(for: window) == nil)
    }

    @Test func deletedTriggerLosesLastRun() throws {
        let keep = vpn("A"), drop = vpn("B"), external = vpn("C")
        let at = Date(timeIntervalSince1970: 1)
        func run(_ t: Trigger) -> TriggerRun {
            TriggerRun(triggerID: t.id, event: .connected, detail: nil, at: at, outcome: .ok)
        }
        let model = TriggerListModel(
            triggers: [keep, drop, external], save: { _ in },
            lastRuns: [keep.id: run(keep), drop.id: run(drop), external.id: run(external)])
        try model.delete(drop)
        #expect(Set(model.lastRuns.keys) == [keep.id, external.id])
        model.applyExternal([keep])
        #expect(Set(model.lastRuns.keys) == [keep.id])
    }

    @Test func lastRunLookup() {
        let item = vpn("A")
        let run = TriggerRun(triggerID: item.id, event: .connected, detail: nil, at: Date(timeIntervalSince1970: 1), outcome: .ok)
        let model = TriggerListModel(triggers: [item], save: { _ in }, lastRuns: [item.id: run])
        #expect(model.lastRun(for: item.id) == run)
        model.lastRuns = [:]
        #expect(model.lastRun(for: item.id) == nil)
    }

    @Test func kindInfoHas39TypesAllAvailable() {
        let all = TriggerKindInfo.all
        #expect(all.count == 39)
        #expect(Set(all.map(\.id)).count == 39)
        let unavailable = all.filter { !$0.isAvailable }
        #expect(unavailable.isEmpty)
        for info in all {
            #expect(Trigger.newDraft(kindID: info.id, existingNames: []) != nil, "\(info.id)")
        }
        let polish = Locale(identifier: "pl_PL")
        let titles = all.map(\.title)
        #expect(titles == titles.sorted { $0.compare($1, locale: polish) == .orderedAscending })
    }
}
