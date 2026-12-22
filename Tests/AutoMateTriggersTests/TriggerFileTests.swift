import Foundation
import Testing
import AutoMateSources

@testable import AutoMateTriggers

@Suite struct TriggerFileTests {
    private func sample() -> [Trigger] {
        let ref = NamedRef(id: "A1B2", name: "VPN firmowy")
        return [
            Trigger(
                name: "VPN praca", group: "Praca", cooldown: .seconds(30), kind: .vpn(services: [ref]),
                events: [.connected, .disconnected], includeDetail: true,
                defaultAction: TriggerAction(shortcut: ShortcutRef(name: "Skupienie", id: "X1")),
                eventActions: [
                    .disconnected: TriggerAction(
                        shortcut: ShortcutRef(name: "OFF"),
                        notify: NotifyTemplate(title: "VPN \"x\"", body: "{detail}\nrozłączony"))
                ]),
            Trigger(
                name: "Spotkanie",
                kind: .calendar(CalendarTriggerSpec(
                    calendars: [NamedRef(id: "c1", name: "Firma")],
                    title: TextPattern(mode: .prefix, value: "Praca"),
                    startOffset: .seconds(-300), endOffset: .seconds(90), includeAllDay: true)),
                events: [.started, .ended], defaultAction: TriggerAction(shortcut: ShortcutRef(name: "Wycisz"))),
            Trigger(
                name: "Aplikacja", enabled: false, runWhenLocked: false,
                kind: .app(apps: [NamedRef(id: "com.apple.Safari", name: "Safari")], delay: .milliseconds(1500)),
                events: [.launched, .quit]),
            Trigger(
                name: "Zasilanie", cooldown: .seconds(3600), kind: .power(batteryThreshold: 20),
                events: [.batteryBelow, .acAdapterConnected]),
            Trigger(
                name: "Mysz", kind: .bluetooth(devices: [NamedRef(id: "AA-BB-CC", name: "Mysz BT 3")]),
                events: [.connected]),
            Trigger(
                name: "Okno",
                kind: .window(
                    app: NamedRef(id: "com.apple.Terminal", name: "Terminal"),
                    title: TextPattern(mode: .regex, value: "^ssh .*$")),
                events: [.matched, .unmatched]),
        ]
    }

    private func parseError(_ yaml: String) -> TriggerFileError? {
        do { _ = try TriggerFile.parse(yaml: yaml) } catch let error as TriggerFileError { return error } catch {}
        return nil
    }

    private let head = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-4000-8000-000000000001
            name: T
            type: vpn

        """

    @Test func roundTripAllKinds() throws {
        let triggers = sample()
        let yaml = TriggerFile.encode(triggers)
        let parsed = try TriggerFile.parse(yaml: yaml)
        #expect(Set(parsed.map(\.id)) == Set(triggers.map(\.id)))
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
        for original in triggers { #expect(byID[original.id] == original) }
        #expect(TriggerFile.encode(parsed) == yaml)  // zapis jest deterministyczny
    }

    /// Znaki, które Yams odrzuca bez ucieczki (C1, nieznaki) albo których nie wolno zgubić.
    private static let hardText = (0x80...0x9F).map { String(UnicodeScalar($0)!) }.joined()
        + "\u{FFFE}\u{FFFF}\u{FEFF}\u{2028}\u{2029}\u{7F}\u{1}\u{0}\u{85}\u{A0}\u{1F600}"

    @Test func hardCharactersRoundTrip() throws {
        let text = "a" + Self.hardText + "b\t\n\r\"\\: #{}[]"
        let trigger = Trigger(
            name: text, group: text, kind: .vpn(services: [NamedRef(id: text, name: text)]), events: [.connected],
            defaultAction: TriggerAction(
                shortcut: ShortcutRef(name: text, id: text), notify: NotifyTemplate(title: text, body: text)))
        let parsed = try TriggerFile.parse(yaml: TriggerFile.encode([trigger]))
        #expect(parsed == [trigger])
    }

    @Test func eachC1AndNoncharacterRoundTripsAlone() throws {
        for scalar in Self.hardText.unicodeScalars {
            let name = "x\(Character(scalar))y"
            let trigger = Trigger(name: name, kind: .power(batteryThreshold: nil), events: [.acAdapterConnected])
            #expect(try TriggerFile.parse(yaml: TriggerFile.encode([trigger])).first?.name == name, "U+\(String(scalar.value, radix: 16))")
        }
    }

    @Test func emptyEventListIsError() {
        let yaml = head + "    vpn: {services: []}\n    events: []\n"
        #expect(parseError(yaml)?.path == "triggers[0].events")
    }

    @Test func emptyWindowTitleIsError() {
        for mode in TextPattern.Mode.allCases {
            let yaml = head.replacingOccurrences(of: "type: vpn", with: "type: window")
                + "    window: {title: {mode: \(mode.rawValue), value: \"\"}}\n    events: [matched]\n"
            #expect(parseError(yaml)?.path == "triggers[0].window.title", "\(mode)")
        }
    }

    @Test func badDurationsAreErrors() {
        for bad in ["\"5\"", "abc", "-5s", "5d", "\"\"", "12", "true"] {
            let yaml = head + "    cooldown: \(bad)\n    vpn: {services: []}\n    events: [connected]\n"
            #expect(parseError(yaml)?.path == "triggers[0].cooldown", "\(bad)")
        }
        let calendar = head.replacingOccurrences(of: "type: vpn", with: "type: calendar")
        for bad in ["abc", "--5m", "5"] {
            let yaml = calendar + "    calendar: {calendars: [], start_offset: \(bad)}\n    events: [started]\n"
            #expect(parseError(yaml)?.path == "triggers[0].calendar.start_offset", "\(bad)")
        }
    }

    @Test func batteryThresholdBounds() throws {
        func yaml(_ value: Int) -> String {
            head.replacingOccurrences(of: "type: vpn", with: "type: power")
                + "    power: {battery_threshold: \(value)}\n    events: [batteryBelow]\n"
        }
        for bad in [0, 100, -1] {
            #expect(parseError(yaml(bad))?.path == "triggers[0].power.battery_threshold", "\(bad)")
        }
        for good in [1, 99] {
            #expect(try TriggerFile.parse(yaml: yaml(good)).first?.kind == .power(batteryThreshold: good))
        }
    }

    @Test func shortcutNameWithDashIsError() {
        let yaml = head + "    vpn: {services: []}\n    events: [connected]\n    actions:\n      default: {shortcut: {name: \"-rm\"}}\n"
        #expect(parseError(yaml)?.path == "triggers[0].actions.default.shortcut.name")
    }

    @Test func emptyAndMissingFile() throws {
        #expect(try TriggerFile.parse(yaml: "").isEmpty)
        #expect(try TriggerFile.parse(yaml: "version: 1\ntriggers: []").isEmpty)
    }

    @Test func unknownKeyIsError() {
        let yaml = head + "    events: [connected]\n    vpn:\n      servces: []\n"
        let error = parseError(yaml)
        #expect(error?.path == "triggers[0].vpn")
    }

    @Test func invalidUUID() {
        let yaml = "version: 1\ntriggers:\n  - id: nope\n    name: T\n    type: vpn\n    vpn: {services: []}\n    events: [connected]\n"
        #expect(parseError(yaml)?.path == "triggers[0].id")
    }

    @Test func duplicateName() {
        let one = "  - id: 5F2C0000-0000-4000-8000-00000000000%d\n    name: T\n    type: vpn\n    vpn: {services: []}\n    events: [connected]\n"
        let yaml = "version: 1\ntriggers:\n" + String(format: one, 1) + String(format: one, 2)
        #expect(parseError(yaml)?.path == "triggers[1].name")
    }

    @Test func eventNotAllowedForKind() {
        let yaml = head + "    vpn: {services: []}\n    events: [started]\n"
        #expect(parseError(yaml)?.path == "triggers[0].events")
    }

    @Test func unknownVersionIsError() {
        #expect(parseError("version: 2\ntriggers: []")?.path == "version")
        #expect(parseError("triggers: []")?.path == "version")
    }

    @Test func invalidRegex() {
        let bad = Trigger(
            name: "R", kind: .window(app: nil, title: TextPattern(mode: .regex, value: "(")), events: [.matched])
        let error = parseError(TriggerFile.encode([bad]))
        #expect(error?.path == "triggers[0].window.title")
    }

    @Test func batteryEventsRequireThreshold() {
        let yaml = head.replacingOccurrences(of: "type: vpn", with: "type: power")
            + "    power: {}\n    events: [batteryBelow]\n"
        #expect(parseError(yaml)?.path == "triggers[0].power.battery_threshold")
    }

    @Test func negativeOffset() throws {
        let yaml = head.replacingOccurrences(of: "type: vpn", with: "type: calendar")
            + "    calendar:\n      calendars: []\n      start_offset: -5m\n      end_offset: 0m\n    events: [started]\n"
        let trigger = try #require(try TriggerFile.parse(yaml: yaml).first)
        guard case .calendar(let spec) = trigger.kind else { Issue.record("zły rodzaj"); return }
        #expect(spec.startOffset == .seconds(-300))
        #expect(spec.endOffset == .zero)
        #expect(TriggerFile.encode([trigger]).contains("start_offset: -5m"))
    }

    @Test func actionForEventFallsBack() {
        let specific = TriggerAction(shortcut: ShortcutRef(name: "A"))
        let fallback = TriggerAction(shortcut: ShortcutRef(name: "B"))
        let trigger = Trigger(
            name: "x", kind: .vpn(services: []), events: [.connected, .disconnected],
            defaultAction: fallback, eventActions: [.connected: specific])
        #expect(trigger.action(for: .connected) == specific)
        #expect(trigger.action(for: .disconnected) == fallback)
    }

    @Test func actionKeyOutsideAllowedEventsIsError() {
        let yaml = head + "    vpn: {services: []}\n    events: [connected]\n    actions:\n      started: {shortcut: {name: A}}\n"
        #expect(parseError(yaml)?.path == "triggers[0].actions")
    }
}

private func make(_ kind: TriggerKind, _ events: Set<TriggerEvent>, name: String = "T") -> Trigger {
    Trigger(name: name, kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
}

@Suite struct SystemTriggerFileTests {
    private let samples: [Trigger] = {
        [
            make(.sleepWake, [.sleep, .wake], name: "Uśpienie"),
            make(.screenLock, [.locked], name: "Blokada"),
            make(.session, [.login, .logout], name: "Sesja"),
            make(.lid, [.closed], name: "Klapa"),
            make(.appearance, [.dark, .light], name: "Wygląd"),
            make(.monitor(displays: []), [.connected], name: "Dowolny monitor"),
            make(.monitor(displays: [NamedRef(id: "UUID-1", name: "LG UltraFine")]), [.connected, .disconnected], name: "Monitor"),
            make(.time(TimeSchedule(unit: .daily, hour: 8, minute: 30, weekdays: [1, 2, 3, 4, 5], catchUp: true)), [.day], name: "Rano"),
            make(.time(TimeSchedule(unit: .hours, every: 2, minute: 5, between: .init(fromMinutes: 22 * 60, toMinutes: 60))), [.hour], name: "Noc"),
            make(.time(TimeSchedule(unit: .minutes, every: 15)), [.minute], name: "Co 15"),
            make(.time(TimeSchedule(unit: .weekly, hour: 10, weekdays: [3])), [.week], name: "Tydzień"),
        ]
    }()

    @Test func roundTripEveryNewKind() throws {
        let yaml = TriggerFile.encode(samples)
        let parsed = try TriggerFile.parse(yaml: yaml)
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
        for original in samples { #expect(byID[original.id] == original, "\(original.name)") }
        #expect(TriggerFile.encode(parsed) == yaml)
    }

    @Test func existingKindsKeepTheirExactEncoding() {
        let vpn = Trigger(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "VPN", kind: .vpn(services: [NamedRef(id: "1", name: "A")]),
            events: [.connected])
        #expect(TriggerFile.encode([vpn]).contains("    vpn:\n      services:\n        - {id: \"1\", name: \"A\"}\n"))
    }

    @Test func parameterlessSectionMayBeMissingOrEmpty() throws {
        let body = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Klapa"
            type: lid
            events: [closed]
        """
        #expect(try TriggerFile.parse(yaml: body).first?.kind == .lid)
        #expect(try TriggerFile.parse(yaml: body.replacingOccurrences(of: "type: lid\n", with: "type: lid\n    lid: {}\n")).first?.kind == .lid)
    }

    @Test func parameterlessSectionRejectsKeys() {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Klapa"
            type: lid
            lid: {x: 1}
            events: [closed]
        """
        #expect(throws: TriggerFileError.self) { try TriggerFile.parse(yaml: yaml) }
    }

    @Test func eventNotAllowedForNewKind() {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Klapa"
            type: lid
            events: [sleep]
        """
        #expect(throws: TriggerFileError.self) { try TriggerFile.parse(yaml: yaml) }
    }

    @Test func timeEventMustMatchUnit() {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Czas"
            type: time
            time: {unit: daily, hour: 8}
            events: [hour]
        """
        #expect(throws: TriggerFileError.self) { try TriggerFile.parse(yaml: yaml) }
    }

    @Test func badTimeScheduleIsRejectedWithPath() {
        func parse(_ section: String) -> TriggerFileError? {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000001
                name: "Czas"
                type: time
                time: \(section)
                events: [day]
            """
            do { _ = try TriggerFile.parse(yaml: yaml); return nil } catch { return error as? TriggerFileError }
        }
        #expect(parse("{unit: daily, hour: 24}") != nil)
        #expect(parse("{unit: yearly}") != nil)
        #expect(parse("{unit: daily, weekdays: [0]}") != nil)
        #expect(parse("{unit: daily, weekdays: []}") != nil)
        #expect(parse("{unit: daily, between: {from: \"25:00\", to: \"01:00\"}}") != nil)
        #expect(parse("{unit: daily, between: {from: 9, to: 17}}") != nil)
        #expect(parse("{unit: daily, bogus: 1}")?.path == "triggers[0].time")
        #expect(parse("{unit: daily, hour: 8}") == nil)
    }

    @Test func betweenAcceptsQuotedClockTimes() throws {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Czas"
            type: time
            time: {unit: hours, between: {from: "22:00", to: "01:30"}}
            events: [day]
        """.replacingOccurrences(of: "events: [day]", with: "events: [hour]")
        let trigger = try #require(TriggerFile.parse(yaml: yaml).first)
        guard case .time(let schedule) = trigger.kind else { Issue.record("zły rodzaj"); return }
        #expect(schedule.between == .init(fromMinutes: 22 * 60, toMinutes: 90))
    }
}

private let hotKey = HotKey(keyCode: 40, modifiers: HotKey.command | HotKey.control, label: "⌃⌘K")

@Suite struct DeviceTriggerFileTests {
    private let samples: [Trigger] = [
        make(.wifi(networks: []), [.connected], name: "Wi-Fi dowolne"),
        make(.wifi(networks: [NamedRef(id: "Dom \"A\"", name: "Dom \"A\"")]), [.connected, .disconnected], name: "Wi-Fi dom"),
        make(.lan, [.connected, .disconnected], name: "LAN"),
        make(.focus, [.focusOn], name: "Skupienie"),
        make(.sun(SunSpec(event: .sunrise, offsetMinutes: -30)), [.sunrise], name: "Wschód"),
        make(.sun(SunSpec(event: .sunset, offsetMinutes: 90)), [.sunset], name: "Zachód"),
        make(.usb(devices: [NamedRef(id: "05ac:12a8:SER1", name: "iPhone")]), [.connected], name: "USB"),
        make(.volume(volumes: []), [.connected, .disconnected], name: "Dyski"),
        make(.audio(minPlaying: .seconds(5)), [.startPlaying, .stopPlaying], name: "Audio"),
        make(.camera(cameras: [NamedRef(id: "uid-1", name: "FaceTime")]), [.on, .off], name: "Kamera"),
        make(.folder(path: "/Users/x/Pobrane \"2026\""), [.added, .modified, .removed], name: "Folder"),
        make(.hotkey(hotKey), [.pressed], name: "Skrót"),
    ]

    @Test func roundTrip() throws {
        let yaml = TriggerFile.encode(samples)
        let parsed = try TriggerFile.parse(yaml: yaml)
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
        for original in samples { #expect(byID[original.id] == original, "\(original.name)") }
        #expect(TriggerFile.encode(parsed) == yaml)
    }

    private func parse(_ type: String, _ section: String?, events: String) -> TriggerFileError? {
        let body = section.map { "\n    \(type): \($0)" } ?? ""
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "T"
            type: \(type)\(body)
            events: [\(events)]
        """
        do { _ = try TriggerFile.parse(yaml: yaml); return nil } catch { return error as? TriggerFileError }
    }

    @Test func parameterlessNewKindsAcceptMissingSection() {
        #expect(parse("lan", nil, events: "connected") == nil)
        #expect(parse("focus", nil, events: "focusOn") == nil)
        #expect(parse("lan", "{x: 1}", events: "connected") != nil)
    }

    @Test func sunParsing() {
        #expect(parse("sun", "{event: sunset, offset: -45m}", events: "sunset") == nil)
        #expect(parse("sun", "{event: noon}", events: "sunset") != nil)
        #expect(parse("sun", "{event: sunset, offset: 13h}", events: "sunset") != nil)
        #expect(parse("sun", "{event: sunset}", events: "sunrise") != nil)            // zdarzenie musi pasować do wschodu/zachodu
    }

    @Test func folderRequiresAbsolutePath() {
        #expect(parse("folder", "{path: \"/tmp/x\"}", events: "added") == nil)
        #expect(parse("folder", "{path: \"tmp/x\"}", events: "added") != nil)
        #expect(parse("folder", "{}", events: "added") != nil)
    }

    @Test func hotkeyNeedsModifierAndValidKeyCode() {
        #expect(parse("hotkey", "{key_code: 40, modifiers: 1, label: \"⌘K\"}", events: "pressed") == nil)
        #expect(parse("hotkey", "{key_code: 40, modifiers: 2, label: \"⇧K\"}", events: "pressed") != nil)   // sam ⇧
        #expect(parse("hotkey", "{key_code: 200, modifiers: 1, label: \"x\"}", events: "pressed") != nil)
        #expect(parse("hotkey", "{key_code: 40, modifiers: 1}", events: "pressed") != nil)
    }

    @Test func audioMinPlayingMustBeADuration() {
        #expect(parse("audio", "{min_playing: 5s}", events: "startPlaying") == nil)
        #expect(parse("audio", "{min_playing: abc}", events: "startPlaying") != nil)
        #expect(parse("audio", "{min_playing: -5s}", events: "startPlaying") != nil)
    }

    @Test func existingFilesStillParseUnchanged() throws {
        let yaml = TriggerFile.encode([make(.vpn(services: [NamedRef(id: "1", name: "A")]), [.connected], name: "VPN")])
        #expect(try TriggerFile.parse(yaml: yaml).count == 1)
        #expect(!yaml.contains("wifi"))
    }
}

@Suite struct YAMLBooleanWordTests {
    @Test func onOffEventsAreQuotedWhenEncoded() {
        let t = Trigger(name: "Kamera", kind: .camera(cameras: []), events: [.on, .off],
                        defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")),
                        eventActions: [.on: TriggerAction(shortcut: ShortcutRef(name: "Włącz")), .off: TriggerAction(shortcut: ShortcutRef(name: "Wyłącz"))])
        let yaml = TriggerFile.encode([t])
        #expect(yaml.contains("events: [\"on\", \"off\"]"))
        #expect(yaml.contains("      \"on\":\n"))
        #expect((try? TriggerFile.parse(yaml: yaml)) == [t])
    }

    @Test func handWrittenUnquotedOnOffStillParses() throws {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "Kamera"
            type: camera
            camera: {cameras: []}
            events: [on, off]
            actions:
              on: { shortcut: { name: "Włącz" } }
              off: { shortcut: { name: "Wyłącz" } }
        """
        let trigger = try #require(TriggerFile.parse(yaml: yaml).first)
        #expect(trigger.events == [.on, .off])
        #expect(trigger.eventActions[.on]?.shortcut?.name == "Włącz")
        #expect(trigger.eventActions[.off]?.shortcut?.name == "Wyłącz")
    }

    @Test func existingEventsAreNotQuoted() {
        let t = Trigger(name: "VPN", kind: .vpn(services: []), events: [.connected, .disconnected])
        #expect(TriggerFile.encode([t]).contains("events: [connected, disconnected]"))
    }
}

@Suite struct SpeakActionFileTests {
    private let speaking = Trigger(
        name: "SMS na głos", kind: .messageReceived(MessageSpec(anySender: true)), events: [.received],
        defaultAction: TriggerAction(speak: SpeakTemplate(text: "Wiadomość od {item}: {detail}", voice: "Zosia", device: NamedRef(id: "uid-1", name: "AirPods \"Pro\""))))
    private let plain = Trigger(
        name: "SMS prosto", kind: .messageReceived(MessageSpec(anySender: true)), events: [.received],
        defaultAction: TriggerAction(speak: SpeakTemplate(text: "{detail}")))

    @Test func speakActionsRoundTrip() throws {
        let yaml = TriggerFile.encode([speaking, plain])
        let parsed = try TriggerFile.parse(yaml: yaml)
        #expect(Set(parsed.map(\.name)) == ["SMS na głos", "SMS prosto"])
        for original in [speaking, plain] { #expect(parsed.first { $0.id == original.id } == original) }
        #expect(TriggerFile.encode(parsed) == yaml)
    }

    @Test func aSpeakOnlyActionIsAValidActionAndAnEmptyOneIsNot() {
        #expect(!TriggerAction(speak: SpeakTemplate(text: "x")).isEmpty)
        #expect(TriggerAction().isEmpty)
    }

    private func parse(_ action: String) -> TriggerFileError? {
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000002
            name: "T"
            type: messageReceived
            messageReceived: {any_sender: true}
            events: [received]
            actions:
              received: \(action)
        """
        do { _ = try TriggerFile.parse(yaml: yaml); return nil } catch { return error as? TriggerFileError }
    }

    @Test func parsingRules() {
        #expect(parse("{speak: {text: \"Cześć\"}}") == nil)
        #expect(parse("{speak: {text: \"Cześć\", voice: Zosia, device: {id: uid, name: Słuchawki}}}") == nil)
        #expect(parse("{speak: {}}") != nil)                                              // brak tekstu
        #expect(parse("{speak: {text: \"\"}}") != nil)
        #expect(parse("{speak: {text: x, głos: Zosia}}") != nil)                           // nieznany klucz
        #expect(parse("{speak: {text: x, voice: \"-v\"}}") != nil)                        // głos nie może wyglądać jak opcja
        #expect(parse("{speak: {text: x, device: {id: uid}}}") != nil)                    // urządzenie wymaga id i nazwy
    }
}

@Suite struct Stage5TriggerFileTests {
    private let samples: [Trigger] = [
        make(.music(MusicSpec(field: .genre, pattern: TextPattern(mode: .contains, value: "Jazz \"cool\""))), [.trackStarted, .trackStopped], name: "Muzyka"),
        make(.activity, [.userAway, .userReturn, .spaceChanged, .screensSleep, .screensWake], name: "Aktywność"),
        make(.mouse(MouseMatch(button: 2, modifiers: HotKey.option | HotKey.control)), [.clicked], name: "Mysz"),
        make(.capture(.either), [.on, .off], name: "Prywatność"),
        make(.network(.ethernet), [.connected, .disconnected], name: "Sieć"),
        make(.idle(threshold: .seconds(600)), [.idle, .returned], name: "Bezczynność"),
        make(.displayCount(minimum: 3), [.connected], name: "Monitory"),
        make(.audioOutput(AudioOutputSpec(kind: .bluetooth, devices: [NamedRef(id: "uid-1", name: "AirPods")])), [.connected, .disconnected], name: "Wyjście"),
        make(.pressure(PressureSpec(metric: .memory, level: 2)), [.thresholdReached, .thresholdCleared], name: "Obciążenie"),
        make(.volume(volumes: [NamedRef(id: "~backup", name: "Nazwa zawiera „backup”")]), [.connected], name: "Dysk po nazwie"),
        make(.messageReceived(MessageSpec(senders: [NamedRef(id: "+48500100200", name: "Ania \"Dom\"")], text: TextPattern(mode: .contains, value: "pilne"))), [.received], name: "SMS od Ani"),
        make(.messageReceived(MessageSpec(anySender: true)), [.received], name: "SMS od każdego"),
        make(.reminder(ReminderSpec(lists: [NamedRef(id: "l1", name: "Zakupy")], dayMinutes: 450)), [.due, .completed], name: "Przypomnienie"),
        make(.clipboard(ClipboardSpec(ignoredApps: [NamedRef(id: "a.b", name: "Sejf")], includeText: true)), [.copied], name: "Schowek"),
        make(.engf, [.protectionOff, .findingAdded], name: "eNGF"),
    ]

    @Test func roundTrip() throws {
        let yaml = TriggerFile.encode(samples)
        let parsed = try TriggerFile.parse(yaml: yaml)
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
        for original in samples { #expect(byID[original.id] == original, "\(original.name)") }
        #expect(TriggerFile.encode(parsed) == yaml)
    }

    private func parse(_ type: String, _ section: String?, events: String) -> TriggerFileError? {
        let body = section.map { "\n    \(type): \($0)" } ?? ""
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000001
            name: "T"
            type: \(type)\(body)
            events: [\(events)]
        """
        do { _ = try TriggerFile.parse(yaml: yaml); return nil } catch { return error as? TriggerFileError }
    }

    @Test func parsingRules() {
        #expect(parse("activity", nil, events: "userAway") == nil)
        #expect(parse("activity", "{x: 1}", events: "userAway") != nil)
        #expect(parse("music", "{field: genre, pattern: {mode: contains, value: Jazz}}", events: "trackStarted") == nil)
        #expect(parse("music", "{field: lyrics, pattern: {mode: contains, value: x}}", events: "trackStarted") != nil)
        #expect(parse("music", "{field: title, pattern: {mode: contains, value: \"\"}}", events: "trackStarted") != nil)
        #expect(parse("mouse", "{button: 2, modifiers: 4}", events: "clicked") == nil)
        #expect(parse("mouse", "{button: 99}", events: "clicked") != nil)
        #expect(parse("mouse", "{button: 0, modifiers: 16}", events: "clicked") != nil)
        #expect(parse("capture", "{kind: either}", events: "\"on\"") == nil)
        #expect(parse("capture", "{kind: scanner}", events: "\"on\"") != nil)
        #expect(parse("network", "{interface: cellular}", events: "connected") == nil)
        #expect(parse("network", "{interface: bluetooth}", events: "connected") != nil)
        #expect(parse("idle", "{threshold: 10m}", events: "idle") == nil)
        #expect(parse("idle", "{threshold: 5s}", events: "idle") != nil)
        #expect(parse("idle", "{threshold: 25h}", events: "idle") != nil)
        #expect(parse("messageReceived", "{senders: [{id: \"+48500100200\", name: Ania}]}", events: "received") == nil)
        #expect(parse("messageReceived", "{any_sender: true}", events: "received") == nil)
        #expect(parse("messageReceived", "{any_sender: true, text: {mode: contains, value: pilne}}", events: "received") == nil)
        #expect(parse("messageReceived", "{}", events: "received") != nil)                          // trzeba wybrać nadawców albo „każdy”
        #expect(parse("messageReceived", "{senders: []}", events: "received") != nil)
        #expect(parse("messageReceived", "{any_sender: \"tak\"}", events: "received") != nil)
        #expect(parse("messageReceived", "{any_sender: true, text: {mode: contains, value: \"\"}}", events: "received") != nil)
        #expect(parse("messageReceived", "{any_sender: true, treść: x}", events: "received") != nil)
        #expect(parse("reminder", "{}", events: "due, completed") == nil)
        #expect(parse("reminder", "{lists: [{id: l1, name: Dom}], all_day_time: \"07:30\"}", events: "completed") == nil)
        #expect(parse("reminder", "{all_day_time: \"25:00\"}", events: "due") != nil)
        #expect(parse("reminder", "{list: Dom}", events: "due") != nil)
        #expect(parse("clipboard", "{}", events: "copied") == nil)
        #expect(parse("clipboard", "{include_text: \"tak\"}", events: "copied") != nil)
        #expect(parse("clipboard", "{text: true}", events: "copied") != nil)
        #expect(parse("displayCount", "{minimum: 2}", events: "connected") == nil)
        #expect(parse("displayCount", "{minimum: 0}", events: "connected") != nil)
        #expect(parse("audioOutput", "{kind: headphones}", events: "connected") == nil)
        #expect(parse("audioOutput", "{devices: [{id: u, name: n}]}", events: "connected") == nil)
        #expect(parse("audioOutput", "{kind: speakers}", events: "connected") != nil)
        #expect(parse("pressure", "{metric: thermal, level: 3}", events: "thresholdReached") == nil)
        #expect(parse("pressure", "{metric: memory, level: 3}", events: "thresholdReached") != nil)
        #expect(parse("pressure", "{metric: disk, level: 1}", events: "thresholdReached") != nil)
    }

    @Test func eventMustMatchTheKind() {
        #expect(parse("idle", "{threshold: 10m}", events: "clicked") != nil)
        #expect(parse("mouse", "{button: 2}", events: "idle") != nil)
    }
}
