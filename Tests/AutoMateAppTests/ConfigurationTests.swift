import Foundation
import Testing
import AutoMateCore
import AutoMateRules
import AutoMateSources
@testable import AutoMateApp

@Suite("Configuration")
struct ConfigurationTests {
    private let full = """
    calendar:
      filter:
        include_free: false
        include_all_day: true
        calendars: [Praca, Klient]
      matchers:
        standup:
          title_contains: standup
          location_contains: Teams
          min_duration: 15m
          max_duration: 2h
          calendars: [Praca]
          include_free: true
          lead: 5m
        sync:
          title_regex: '^(1:1|sync)\\b'
    rules:
      - name: wycisz
        when:
          all:
            - { key: vpn.connected, is: true }
            - { key: calendar.match.standup.active, is: true }
            - { key: calendar.match.standup.upcoming, is: false }
        on_enter: [ { shortcut: Wycisz } ]
    """

    private func error(_ yaml: String) -> RuleParseError? {
        do { _ = try Configuration.parse(yaml: yaml); return nil } catch { return error as? RuleParseError }
    }

    @Test func keysOfEverySourceTheDaemonRegistersAreAccepted() throws {
        for key in ["screen.locked", "appearance.mode", "net.internet", "intermezzo.meeting", "messages.count", "clipboard.count", "source.clipboard.status", "source.screen.status"] {
            let yaml = "rules:\n  - { name: r, when: { key: \(key), is: true }, on_enter: [ { shortcut: X } ] }"
            #expect(throws: Never.self, "\(key)") { _ = try Configuration.parse(yaml: yaml) }
        }
        #expect(throws: RuleParseError.self) {
            _ = try Configuration.parse(yaml: "rules:\n  - { name: r, when: { key: scren.locked, is: true }, on_enter: [ { shortcut: X } ] }")
        }
    }

    @Test("ręczne dopasowanie nie może zajmować przedrostka t- (należy do wyzwalaczy z GUI)")
    func reservedMatcherPrefix() {
        let parsed = error("calendar:\n  matchers:\n    t-x: { title_contains: a }\nrules: []\n")
        #expect(parsed?.path == "calendar.matchers.t-x")
        // Sam przedrostek jest zastrzeżony; podobne nazwy zostają dozwolone.
        #expect(error("calendar:\n  matchers:\n    tx: { title_contains: a }\n    T-x: { title_contains: a }\nrules: []\n") == nil)
    }

    @Test("parsuje filtr, dopasowania i reguły")
    func parsesEverything() throws {
        let config = try Configuration.parse(yaml: full)

        #expect(config.calendarFilter.excludeAllDay == false)
        #expect(config.calendarFilter.excludeFree == true)
        #expect(config.calendarFilter.calendars == ["Praca", "Klient"])
        let standup = try #require(config.matchers.first { $0.name == "standup" })
        #expect(standup.titleContains == "standup")
        #expect(standup.locationContains == "Teams")
        #expect(standup.minDuration == .seconds(900))
        #expect(standup.maxDuration == .seconds(7200))
        #expect(standup.calendars == ["Praca"])
        #expect(standup.includeFree)
        #expect(standup.lead == .seconds(300))
        #expect(config.matchers.count == 2)
        #expect(config.rules.map(\.name) == ["wycisz"])
    }

    @Test("domyślnie: filtr domyślny, brak dopasowań")
    func defaults() throws {
        let config = try Configuration.parse(yaml: """
        rules:
          - { name: r, when: { key: vpn.connected, is: true }, on_enter: [ { shortcut: X } ] }
        """)
        #expect(config.calendarFilter == .default)
        #expect(config.matchers.isEmpty)
    }

    @Test("nieznane klucze na każdym poziomie są błędem ze ścieżką")
    func unknownKeys() {
        #expect(error("foo: 1\nrules: []")?.path == "foo")
        #expect(error("calendar: { filtr: {} }\nrules: []")?.path == "calendar.filtr")
        #expect(error("calendar: { filter: { include_fre: true } }\nrules: []")?.path == "calendar.filter.include_fre")
        #expect(error("calendar: { matchers: { a: { titel_contains: x } } }\nrules: []")?.path == "calendar.matchers.a.titel_contains")
    }

    @Test("zły regex, zły czas i zły typ są błędami")
    func invalidValues() {
        #expect(error("calendar: { matchers: { a: { title_regex: '(' } } }\nrules: []")?.path == "calendar.matchers.a.title_regex")
        #expect(error("calendar: { matchers: { a: { lead: soon } } }\nrules: []")?.path == "calendar.matchers.a.lead")
        #expect(error("calendar: { matchers: { a: { min_duration: 2h, max_duration: 1h } } }\nrules: []")?.path == "calendar.matchers.a")
        #expect(error("calendar: { filter: { include_free: yes_please } }\nrules: []")?.path == "calendar.filter.include_free")
        #expect(error("calendar: { matchers: { a: { calendars: Praca } } }\nrules: []")?.path == "calendar.matchers.a.calendars")
    }

    @Test("nazwa dopasowania musi być bezpieczna w kluczu (litery, cyfry, _ i -)")
    func matcherNames() {
        #expect(error("calendar: { matchers: { 'a.b': { title_contains: x } } }\nrules: []")?.path == "calendar.matchers.a.b")
        #expect(error("calendar: { matchers: { 'dobra-nazwa_1': { title_contains: x } } }\nrules: []") == nil)
    }

    // MARK: - Walidacja krzyżowa kluczy w regułach

    private func rule(_ key: String) -> String {
        "rules:\n  - { name: r, when: { key: \(key), is: true }, on_enter: [ { shortcut: X } ] }"
    }

    @Test("reguła odwołująca się do nieistniejącego dopasowania jest błędem")
    func undefinedMatcher() {
        #expect(error(rule("calendar.match.nope.active"))?.path == "rules[0].when")
    }

    @Test("literówka w kluczu znanego źródła jest błędem")
    func typoInKey() {
        #expect(error(rule("vpn.conected"))?.path == "rules[0].when")
        #expect(error(rule("calendar.busyy"))?.path == "rules[0].when")
    }

    @Test("upcoming wymaga lead w dopasowaniu")
    func upcomingNeedsLead() {
        let yaml = "calendar: { matchers: { a: { title_contains: x } } }\n" + rule("calendar.match.a.upcoming")
        #expect(error(yaml)?.path == "rules[0].when")
        let withLead = "calendar: { matchers: { a: { title_contains: x, lead: 5m } } }\n" + rule("calendar.match.a.upcoming")
        #expect(error(withLead) == nil)
    }

    @Test("znane klucze przechodzą: vpn.*, calendar.busy, status źródła")
    func knownKeys() {
        #expect(error(rule("vpn.connected")) == nil)
        #expect(error(rule("vpn.interfaces")) == nil)
        #expect(error(rule("calendar.busy")) == nil)
        #expect(error(rule("source.calendar.status")) == nil)
    }

    @Test("klucze zasilania są znane, a literówka w power.* jest błędem")
    func powerKeys() {
        #expect(error(rule("power.on_battery")) == nil)
        #expect(error(rule("power.battery_level")) == nil)
        #expect(error(rule("source.power.status")) == nil)
        #expect(error(rule("power.batery_level"))?.path == "rules[0].when")
    }

    @Test("klucze aplikacji są znane, a literówka w app.* jest błędem")
    func appKeys() {
        #expect(error(rule("app.frontmost.bundle_id")) == nil)
        #expect(error(rule("app.running")) == nil)
        #expect(error(rule("app.frontmost.bundleid"))?.path == "rules[0].when")
    }

    @Test("klucze Bluetooth są znane, a literówka w bluetooth.* jest błędem")
    func bluetoothKeys() {
        #expect(error(rule("bluetooth.connected")) == nil)
        #expect(error(rule("bluetooth.count")) == nil)
        #expect(error(rule("bluetooth.conected"))?.path == "rules[0].when")
    }

    @Test("window.title jest znany, a literówka w window.* jest błędem")
    func windowKeys() {
        #expect(error(rule("window.title")) == nil)
        #expect(error(rule("window.titel"))?.path == "rules[0].when")
    }

    @Test("status nieistniejącego źródła (literówka) jest błędem, rejestrowanych — nie")
    func sourceStatusTypo() {
        #expect(error(rule("source.calender.status"))?.path == "rules[0].when")
        #expect(error(rule("source.vpnn.status"))?.path == "rules[0].when")
        #expect(error(rule("source.vpn.status")) == nil)
        #expect(error(rule("source.calendar.status")) == nil)
    }

    @Test("klucze wszystkich reguł są zbierane do jednej listy żądań")
    func collectsDemandedKeys() throws {
        let config = try Configuration.parse(yaml: full)
        #expect(config.demandedKeys.contains("vpn.connected"))
        #expect(config.demandedKeys.contains("calendar.match.standup.active"))
    }
}
