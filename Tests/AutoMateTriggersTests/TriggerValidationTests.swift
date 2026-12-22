import Foundation
import Testing
import AutoMateSources

@testable import AutoMateTriggers

@Suite struct TriggerValidationTests {
    private let ref = NamedRef(id: "x", name: "X")

    private func invalidSamples() -> [Trigger] {
        let ok = TriggerAction(shortcut: ShortcutRef(name: "S"))
        return [
            Trigger(name: "", kind: .vpn(services: [ref]), events: [.connected]),
            Trigger(name: "Zajęta", kind: .vpn(services: [ref]), events: [.connected]),
            Trigger(name: "T", kind: .vpn(services: [ref]), events: []),
            Trigger(name: "T", kind: .vpn(services: [ref]), events: [.started]),
            Trigger(name: "T", kind: .power(batteryThreshold: nil), events: [.batteryBelow]),
            Trigger(name: "T", kind: .power(batteryThreshold: 0), events: [.acAdapterConnected]),
            Trigger(name: "T", kind: .power(batteryThreshold: 100), events: [.batteryAbove]),
            Trigger(
                name: "T", kind: .calendar(CalendarTriggerSpec(calendars: [ref], title: TextPattern(mode: .regex, value: "("))),
                events: [.started]),
            Trigger(name: "T", kind: .vpn(services: [ref]), events: [.connected],
                    defaultAction: TriggerAction(shortcut: ShortcutRef(name: "-rm"))),
            Trigger(name: "T", kind: .vpn(services: [ref]), events: [.connected], defaultAction: TriggerAction()),
            Trigger(name: "T", kind: .vpn(services: [ref]), events: [.connected], eventActions: [.started: ok]),
            Trigger(name: "T", kind: .vpn(services: []), events: [.connected]),
            Trigger(name: "T", kind: .calendar(CalendarTriggerSpec(calendars: [])), events: [.started]),
            Trigger(name: "T", kind: .app(apps: [], delay: .zero), events: [.launched]),
            Trigger(name: "T", kind: .bluetooth(devices: []), events: [.connected]),
            Trigger(name: "T", kind: .window(app: nil, title: TextPattern(mode: .contains, value: "")), events: [.matched]),
            Trigger(name: "T", kind: .window(app: nil, title: TextPattern(mode: .regex, value: "[")), events: [.matched]),
            Trigger(name: "T", cooldown: .seconds(-5), kind: .vpn(services: [ref]), events: [.connected]),
        ]
    }

    private func validSamples() -> [Trigger] {
        [
            Trigger(name: "A", kind: .vpn(services: [ref]), events: [.connected, .disconnected],
                    defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S", id: "1"))),
            Trigger(name: "B", kind: .power(batteryThreshold: 20), events: [.batteryBelow]),
            Trigger(name: "C", kind: .power(batteryThreshold: nil), events: [.acAdapterConnected]),
            Trigger(
                name: "D",
                kind: .calendar(CalendarTriggerSpec(
                    calendars: [ref], title: TextPattern(mode: .regex, value: "^a+$"), startOffset: .seconds(-300))),
                events: [.started, .ended],
                eventActions: [.ended: TriggerAction(notify: NotifyTemplate(title: "t", body: "b"))]),
            Trigger(name: "E", kind: .window(app: nil, title: TextPattern(mode: .contains, value: "ssh")), events: [.matched]),
        ]
    }

    @Test func invalidTriggersHaveProblems() {
        for trigger in invalidSamples() {
            #expect(!TriggerValidation.problems(trigger, existingNames: ["Zajęta"]).isEmpty, "\(trigger.name) \(trigger.kind)")
        }
    }

    @Test func validTriggersHaveNoProblemsAndRoundTrip() throws {
        for trigger in validSamples() {
            #expect(TriggerValidation.problems(trigger, existingNames: []).isEmpty)
        }
        let parsed = try TriggerFile.parse(yaml: TriggerFile.encode(validSamples()))
        #expect(parsed.count == 5)
    }

    /// Co formularz uzna za poprawne, demon musi umieć wczytać (w tym nietypowe teksty i wszystkie rodzaje).
    @Test func validationCleanImpliesParseableAcrossWideSample() throws {
        let texts = [
            "zwykły", "on", "no", "12:30", "0x1F", "~", "null", "- x", "#c", "a: b", "{x}", "[y]", "\"q\"", "\\", "'",
            "ą\tb", "linia\nkolejna", " spacje wokół ", "\u{85}\u{9F}\u{FFFE}\u{FFFF}", "\u{1F600}", "%TAG", "!tag", "&a", "*b",
        ]
        let ok = TriggerAction(shortcut: ShortcutRef(name: "S", id: "1"))
        var checked = 0
        func check(_ trigger: Trigger) throws {
            guard TriggerValidation.problems(trigger, existingNames: []).isEmpty else { return }
            checked += 1
            let parsed = try TriggerFile.parse(yaml: TriggerFile.encode([trigger]))
            #expect(parsed.first?.kind == trigger.kind, "\(trigger.kind)")
            #expect(parsed.first?.name == trigger.name)
        }
        for text in texts {
            let refs = [NamedRef(id: text, name: text)]
            let kinds: [TriggerKind] = [
                .vpn(services: refs), .bluetooth(devices: refs), .app(apps: refs, delay: .milliseconds(1500)),
                .power(batteryThreshold: 1), .power(batteryThreshold: 99),
                .calendar(CalendarTriggerSpec(
                    calendars: refs, title: TextPattern(mode: .contains, value: text),
                    startOffset: .seconds(-90), endOffset: .seconds(3600), includeAllDay: true)),
                .window(app: refs[0], title: TextPattern(mode: .equals, value: text)),
                .window(app: nil, title: TextPattern(mode: .prefix, value: text)),
            ]
            for kind in kinds {
                for events in [kind.allowedEvents, Set([kind.allowedEvents.min { $0.rawValue < $1.rawValue }!])] {
                    try check(Trigger(
                        name: text, group: text, cooldown: .seconds(30), kind: kind, events: events,
                        defaultAction: ok, eventActions: [events.first!: TriggerAction(notify: NotifyTemplate(title: text, body: text))]))
                }
            }
        }
        #expect(checked > 300)
    }

    @Test func messagesArePolish() {
        let trigger = Trigger(name: "", kind: .vpn(services: [ref]), events: [])
        #expect(TriggerValidation.problems(trigger, existingNames: []) == [
            "Nazwa nie może być pusta.", "Wybierz co najmniej jedno zdarzenie.",
        ])
    }
}

@Suite struct SystemTriggerValidationTests {
    private func problems(_ kind: TriggerKind, _ events: Set<TriggerEvent>) -> [String] {
        TriggerValidation.problems(
            Trigger(name: "T", kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S"))),
            existingNames: [])
    }

    @Test func parameterlessKindsAreValid() {
        #expect(problems(.sleepWake, [.sleep]).isEmpty)
        #expect(problems(.screenLock, [.locked, .unlocked]).isEmpty)
        #expect(problems(.session, [.login]).isEmpty)
        #expect(problems(.lid, [.closed]).isEmpty)
        #expect(problems(.appearance, [.dark]).isEmpty)
        #expect(problems(.monitor(displays: []), [.connected]).isEmpty)
    }

    @Test func eventsOutsideKindAreRejected() {
        #expect(!problems(.lid, [.sleep]).isEmpty)
        #expect(!problems(.sleepWake, [.closed]).isEmpty)
        #expect(!problems(.time(TimeSchedule(unit: .daily)), [.hour]).isEmpty)
    }

    @Test func badScheduleIsReportedInPolish() {
        let result = problems(.time(TimeSchedule(unit: .minutes, every: 0)), [.minute])
        #expect(result.contains { $0.contains("N musi mieścić się") })
        #expect(!problems(.time(TimeSchedule(unit: .daily, weekdays: [])), [.day]).isEmpty)
    }

    @Test func validNewTriggersRoundTrip() throws {
        let triggers = [
            Trigger(name: "A", kind: .time(TimeSchedule(unit: .daily, hour: 7)), events: [.day],
                    defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S"))),
            Trigger(name: "B", kind: .monitor(displays: [NamedRef(id: "U", name: "LG")]), events: [.connected],
                    defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S"))),
        ]
        for t in triggers {
            #expect(TriggerValidation.problems(t, existingNames: []).isEmpty)
            #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
        }
    }
}

@Suite struct DeviceTriggerValidationTests {
    private func problems(_ kind: TriggerKind, _ events: Set<TriggerEvent>) -> [String] {
        TriggerValidation.problems(
            Trigger(name: "T", kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S"))),
            existingNames: [])
    }

    @Test func listKindsAcceptEmptySelectionAsAny() {
        #expect(problems(.wifi(networks: []), [.connected]).isEmpty)
        #expect(problems(.usb(devices: []), [.connected]).isEmpty)
        #expect(problems(.volume(volumes: []), [.disconnected]).isEmpty)
        #expect(problems(.messageReceived(MessageSpec(anySender: true)), [.received]).isEmpty)
        #expect(problems(.messageReceived(MessageSpec(senders: [NamedRef(id: "a@x.pl", name: "A")])), [.received]).isEmpty)
        #expect(!problems(.messageReceived(MessageSpec()), [.received]).isEmpty)                  // ani nadawcy, ani „każdy nadawca”
        #expect(!problems(.messageReceived(MessageSpec(anySender: true, text: TextPattern(mode: .regex, value: "("))), [.received]).isEmpty)
        #expect(!problems(.messageReceived(MessageSpec(anySender: true)), [.connected]).isEmpty)
        #expect(problems(.engf, [.protectionOff, .lockdownOn]).isEmpty)
        #expect(!problems(.engf, [.connected]).isEmpty)           // zdarzenie spoza rodzaju
        #expect(problems(.camera(cameras: []), [.on]).isEmpty)
        #expect(problems(.lan, [.connected]).isEmpty)
        #expect(problems(.focus, [.focusOn]).isEmpty)
    }

    @Test func sunOffsetIsLimitedToTwelveHours() {
        #expect(problems(.sun(SunSpec(event: .sunset, offsetMinutes: 720)), [.sunset]).isEmpty)
        #expect(!problems(.sun(SunSpec(event: .sunset, offsetMinutes: 721)), [.sunset]).isEmpty)
        #expect(!problems(.sun(SunSpec(event: .sunset, offsetMinutes: -721)), [.sunset]).isEmpty)
        #expect(!problems(.sun(SunSpec(event: .sunrise)), [.sunset]).isEmpty)        // zdarzenie niezgodne z rodzajem
    }

    @Test func audioMinPlayingBounds() {
        #expect(problems(.audio(minPlaying: .seconds(3600)), [.startPlaying]).isEmpty)
        #expect(!problems(.audio(minPlaying: .seconds(3601)), [.startPlaying]).isEmpty)
        #expect(!problems(.audio(minPlaying: .seconds(-1)), [.startPlaying]).isEmpty)
    }

    @Test func folderNeedsAbsolutePath() {
        #expect(problems(.folder(path: "/Users/x"), [.added]).isEmpty)
        #expect(!problems(.folder(path: ""), [.added]).isEmpty)
        #expect(!problems(.folder(path: "relatywna"), [.added]).isEmpty)
    }

    @Test func hotkeyNeedsRecordedKeyWithModifier() {
        #expect(problems(.hotkey(HotKey(keyCode: 40, modifiers: HotKey.command, label: "⌘K")), [.pressed]).isEmpty)
        #expect(!problems(.hotkey(HotKey(keyCode: -1, modifiers: 0, label: "")), [.pressed]).isEmpty)       // świeży szkic
        #expect(!problems(.hotkey(HotKey(keyCode: 40, modifiers: HotKey.shift, label: "⇧K")), [.pressed]).isEmpty)
    }

    @Test func reminderNeedsAValidDayTime() {
        #expect(problems(.reminder(ReminderSpec()), [.due, .completed]).isEmpty)
        #expect(!problems(.reminder(ReminderSpec(dayMinutes: 1440)), [.due]).isEmpty)
        #expect(!problems(.reminder(ReminderSpec()), [.received]).isEmpty)
    }

    @Test func validTriggersRoundTripThroughTheFile() throws {
        let kinds: [TriggerKind] = [
            .wifi(networks: [NamedRef(id: "Dom", name: "Dom")]), .lan, .focus,
            .sun(SunSpec(event: .sunrise, offsetMinutes: -15)), .usb(devices: []), .volume(volumes: []),
            .engf, .messageReceived(MessageSpec(anySender: true)), .reminder(ReminderSpec()), .clipboard(ClipboardSpec()), .audio(minPlaying: .seconds(3)), .camera(cameras: []), .folder(path: "/tmp/f"),
            .hotkey(HotKey(keyCode: 0, modifiers: HotKey.command | HotKey.option, label: "⌥⌘A")),
        ]
        for kind in kinds {
            let events = kind.allowedEvents
            let trigger = Trigger(name: "T", kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
            #expect(TriggerValidation.problems(trigger, existingNames: []).isEmpty, "\(kind.typeName)")
            #expect(try TriggerFile.parse(yaml: TriggerFile.encode([trigger])) == [trigger], "\(kind.typeName)")
        }
    }
}

@Suite struct Stage5TriggerValidationTests {
    private func problems(_ kind: TriggerKind, _ events: Set<TriggerEvent>) -> [String] {
        TriggerValidation.problems(
            Trigger(name: "T", kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S"))),
            existingNames: [])
    }

    @Test func musicNeedsAPatternAndAValidRegex() {
        func spec(_ mode: TextPattern.Mode, _ value: String) -> TriggerKind {
            .music(MusicSpec(field: .title, pattern: TextPattern(mode: mode, value: value)))
        }
        #expect(problems(spec(.contains, "Jazz"), [.trackStarted]).isEmpty)
        #expect(!problems(spec(.contains, ""), [.trackStarted]).isEmpty)
        #expect(!problems(spec(.regex, "("), [.trackStarted]).isEmpty)
        #expect(problems(spec(.regex, "^Blue"), [.trackStarted]).isEmpty)
    }

    @Test func boundsOfNumericKinds() {
        #expect(problems(.mouse(MouseMatch(button: 2)), [.clicked]).isEmpty)
        #expect(!problems(.mouse(MouseMatch(button: 16)), [.clicked]).isEmpty)
        #expect(!problems(.mouse(MouseMatch(button: 0, modifiers: 16)), [.clicked]).isEmpty)
        #expect(problems(.idle(threshold: .seconds(10)), [.idle]).isEmpty)
        #expect(!problems(.idle(threshold: .seconds(9)), [.idle]).isEmpty)
        #expect(!problems(.idle(threshold: .seconds(86_401)), [.idle]).isEmpty)
        #expect(problems(.displayCount(minimum: 16), [.connected]).isEmpty)
        #expect(!problems(.displayCount(minimum: 0), [.connected]).isEmpty)
        #expect(!problems(.displayCount(minimum: 17), [.connected]).isEmpty)
    }

    @Test func pressureLevelsDependOnTheMetric() {
        #expect(problems(.pressure(PressureSpec(metric: .thermal, level: 3)), [.thresholdReached]).isEmpty)
        #expect(!problems(.pressure(PressureSpec(metric: .memory, level: 3)), [.thresholdReached]).isEmpty)
        #expect(!problems(.pressure(PressureSpec(metric: .thermal, level: 0)), [.thresholdReached]).isEmpty)
    }

    @Test func validStage5TriggersRoundTripThroughTheFile() throws {
        let kinds: [TriggerKind] = [
            .music(MusicSpec(field: .artist, pattern: TextPattern(mode: .equals, value: "Miles"))), .activity,
            .mouse(MouseMatch(button: 3, modifiers: HotKey.command)), .capture(.microphone), .network(.wifi),
            .idle(threshold: .seconds(1800)), .displayCount(minimum: 2), .audioOutput(AudioOutputSpec(kind: .airplay)),
            .pressure(PressureSpec(metric: .thermal, level: 1)),
        ]
        for kind in kinds {
            let trigger = Trigger(name: "T", kind: kind, events: kind.allowedEvents, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
            #expect(TriggerValidation.problems(trigger, existingNames: []).isEmpty, "\(kind.typeName)")
            #expect(try TriggerFile.parse(yaml: TriggerFile.encode([trigger])) == [trigger], "\(kind.typeName)")
        }
    }
}

@Suite struct SpeakActionValidationTests {
    private func problems(_ action: TriggerAction) -> [String] {
        TriggerValidation.problems(
            Trigger(name: "T", kind: .messageReceived(MessageSpec(anySender: true)), events: [.received], defaultAction: action), existingNames: [])
    }

    @Test func aSensibleSpeakActionIsValid() {
        #expect(problems(TriggerAction(speak: SpeakTemplate(text: "{detail}", voice: "Zosia", device: NamedRef(id: "u", name: "n")))).isEmpty)
    }

    @Test func emptyTextAndOptionLikeVoicesAreRejected() {
        #expect(!problems(TriggerAction(speak: SpeakTemplate(text: "  "))).isEmpty)
        #expect(!problems(TriggerAction(speak: SpeakTemplate(text: "x", voice: "-v"))).isEmpty)
        #expect(!problems(TriggerAction(speak: SpeakTemplate(text: "x", device: NamedRef(id: "", name: "n")))).isEmpty)
    }
}
