import Foundation
import Testing
import AutoMateCore
import AutoMateSources
@testable import AutoMateTriggers

private typealias Snapshot = [StateKey: StateValue]

private func trigger(_ kind: TriggerKind, _ events: Set<TriggerEvent>) -> Trigger {
    Trigger(name: "t", kind: kind, events: events)
}

private func fires(_ t: Trigger, _ old: Snapshot, _ new: Snapshot) -> [String] {
    TriggerDetector.fires(for: t, old: old, new: new).map { "\($0.event.rawValue):\($0.itemID):\($0.detail ?? "-")" }
}

private func set(_ items: String...) -> StateValue { .set(Set(items)) }

@Suite struct TriggerDetectorTests {
    let vpn = trigger(
        .vpn(services: [NamedRef(id: "1", name: "VPN firmowy"), NamedRef(id: "2", name: "WARSZTAT")]),
        [.connected, .disconnected])

    @Test func vpnConnectAndDisconnect() {
        #expect(fires(vpn, ["vpn.active": set()], ["vpn.active": set("WARSZTAT")]) == ["connected:WARSZTAT:WARSZTAT"])
        #expect(fires(vpn, ["vpn.active": set("WARSZTAT")], ["vpn.active": set()]) == ["disconnected:WARSZTAT:WARSZTAT"])
    }

    @Test func vpnTwoServicesFireSeparately() {
        let a: Snapshot = ["vpn.active": set()]
        let b: Snapshot = ["vpn.active": set("VPN firmowy")]
        let c: Snapshot = ["vpn.active": set("VPN firmowy", "WARSZTAT")]
        #expect(fires(vpn, a, b) == ["connected:VPN firmowy:VPN firmowy"])
        #expect(fires(vpn, b, c) == ["connected:WARSZTAT:WARSZTAT"])
    }

    @Test func vpnUnselectedIgnored() {
        #expect(fires(vpn, ["vpn.active": set()], ["vpn.active": set("Inny")]).isEmpty)
    }

    @Test func calendarStartedEnded() {
        let t = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let key = StateKey("calendar.match.t-\(t.id.uuidString.lowercased()).events")
        #expect(fires(t, [key: set()], [key: set("1\tSpotkanie")]) == ["started:1:Spotkanie"])
        #expect(fires(t, [key: set("1\tSpotkanie")], [key: set()]) == ["ended:1:Spotkanie"])
    }

    @Test func calendarBackToBack() {
        let t = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let key = StateKey("calendar.match.t-\(t.id.uuidString.lowercased()).events")
        #expect(fires(t, [key: set("1\tA")], [key: set("2\tB")]) == ["ended:1:A", "started:2:B"])
    }

    let app = trigger(
        .app(apps: [NamedRef(id: "com.a", name: "A"), NamedRef(id: "com.b", name: "B")], delay: .zero),
        [.launched, .quit, .activated, .deactivated])

    @Test func appLaunchQuit() {
        #expect(fires(app, ["app.running_all": set("com.x")], ["app.running_all": set("com.x", "com.a")])
            == ["launched:com.a:com.a"])
        #expect(fires(app, ["app.running_all": set("com.a", "com.x")], ["app.running_all": set("com.x")])
            == ["quit:com.a:com.a"])
    }

    @Test func appFrontmostSwitch() {
        let k = StateKey("app.frontmost.bundle_id")
        let r = StateKey("app.running_all")
        #expect(fires(app, [r: set(), k: "com.a"], [r: set(), k: "com.b"])
            == ["deactivated:com.a:com.a", "activated:com.b:com.b"])
        #expect(fires(app, [r: set(), k: "com.a"], [r: set(), k: "com.x"]) == ["deactivated:com.a:com.a"])
    }

    let power = trigger(.power(batteryThreshold: 20),
                        [.acAdapterConnected, .acAdapterDisconnected, .batteryAbove, .batteryBelow])

    @Test func powerAdapter() {
        let k = StateKey("power.source")
        #expect(fires(power, [k: "battery"], [k: "ac"]) == ["acAdapterConnected:power:ac"])
        #expect(fires(power, [k: "ac"], [k: "battery"]) == ["acAdapterDisconnected:power:battery"])
        #expect(fires(power, [k: "battery"], [k: "ups"]) == ["acAdapterConnected:power:ups"])
    }

    @Test func powerUnknownOldNoFire() {
        #expect(fires(power, [:], ["power.source": "ac"]).isEmpty)
        #expect(fires(power, [:], ["power.battery_level": 10]).isEmpty)
    }

    @Test func batteryCrossesThresholdOnce() {
        let k = StateKey("power.battery_level")
        let levels = [21, 20, 19, 18]
        var below: [String] = []
        for (a, b) in zip(levels, levels.dropFirst()) {
            below += fires(power, [k: .int(a)], [k: .int(b)])
        }
        #expect(below == ["batteryBelow:power:19%"])
        #expect(fires(power, [k: 19], [k: 21]) == ["batteryAbove:power:21%"])
    }

    @Test func bluetoothByAddress() {
        let t = trigger(.bluetooth(devices: [NamedRef(id: "AA", name: "Mysz BT")]), [.connected, .disconnected])
        let k = StateKey("bluetooth.addresses")
        #expect(fires(t, [k: set()], [k: set("AA", "BB")]) == ["connected:AA:Mysz BT"])
        #expect(fires(t, [k: set("AA")], [k: set()]) == ["disconnected:AA:Mysz BT"])
    }

    @Test func windowRegexMatch() {
        let t = trigger(.window(app: NamedRef(id: "com.a", name: "A"), title: TextPattern(mode: .regex, value: "^Doc \\d+$")),
                        [.matched, .unmatched])
        let front = StateKey("app.frontmost.bundle_id"), title = StateKey("window.title")
        let off: Snapshot = [front: "com.a", title: "Inne"]
        let on: Snapshot = [front: "com.a", title: "Doc 12"]
        #expect(fires(t, off, on) == ["matched:window:Doc 12"])
        #expect(fires(t, on, off) == ["unmatched:window:Doc 12"])
        #expect(fires(t, on, [front: "com.b", title: "Doc 12"]) == ["unmatched:window:Doc 12"])
    }

    @Test func keyAppearingDoesNotFire() {
        #expect(fires(vpn, [:], ["vpn.active": set("WARSZTAT")]).isEmpty)
        #expect(fires(app, [:], ["app.running_all": set("com.a")]).isEmpty)
        let bt = trigger(.bluetooth(devices: [NamedRef(id: "AA", name: "R")]), [.connected, .disconnected])
        #expect(fires(bt, [:], ["bluetooth.addresses": set("AA")]).isEmpty)
        let cal = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let key = StateKey("calendar.match.t-\(cal.id.uuidString.lowercased()).events")
        #expect(fires(cal, [:], [key: set("1\tA")]).isEmpty)
    }

    @Test func keyDisappearingDoesNotFire() {
        #expect(fires(vpn, ["vpn.active": set("WARSZTAT")], [:]).isEmpty)
        #expect(fires(app, ["app.running_all": set("com.a")], [:]).isEmpty)
    }

    @Test func appFiresRequireRunningKeyBothSides() {
        let k = StateKey("app.frontmost.bundle_id")
        #expect(fires(app, [k: "com.a"], [k: "com.b"]).isEmpty)
        #expect(fires(app, ["app.running_all": set(), k: "com.a"], [k: "com.b"]).isEmpty)
        #expect(fires(app, [k: "com.a"], ["app.running_all": set(), k: "com.b"]).isEmpty)
    }

    @Test func calendarRenameDoesNotFire() {
        let t = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let key = StateKey("calendar.match.t-\(t.id.uuidString.lowercased()).events")
        #expect(fires(t, [key: set("1\tStary")], [key: set("1\tNowy")]).isEmpty)
        #expect(fires(t, [key: set("1\tA", "2\tB")], [key: set("1\tA2", "3\tC")]) == ["ended:2:B", "started:3:C"])
    }

    @Test func eventsFilteredBySelection() {
        let t = trigger(.vpn(services: [NamedRef(id: "1", name: "X")]), [.connected])
        #expect(fires(t, ["vpn.active": set("X")], ["vpn.active": set()]).isEmpty)
    }

    @Test func calendarMatcherCompilation() throws {
        let spec = CalendarTriggerSpec(
            calendars: [NamedRef(id: "cal1", name: "Praca")],
            title: TextPattern(mode: .prefix, value: "Pra.ca"),
            startOffset: .seconds(-60), endOffset: .seconds(30))
        let t = trigger(.calendar(spec), [.started])
        let m = try #require(t.calendarMatcher)
        #expect(m.name == "t-" + t.id.uuidString.lowercased())
        #expect(m.titleRegex == "^Pra\\.ca")
        #expect(m.publishesEvents && m.includeFree)
        #expect(m.startOffset == .seconds(-60) && m.endOffset == .seconds(30))
        #expect(m.calendars == nil)
        let f = try #require(m.filter)
        #expect(f.excludeAllDay && f.excludeDeclined && f.excludeCancelled && !f.excludeFree)
        #expect(f.calendars == ["cal1"])
        #expect(t.demandedKeys == [StateKey("calendar.match.\(m.name).events")])
        #expect(vpn.calendarMatcher == nil)
    }

    @Test func calendarTitleModes() throws {
        func matcher(_ p: TextPattern?) throws -> CalendarMatcher {
            try #require(trigger(.calendar(CalendarTriggerSpec(calendars: [], title: p, includeAllDay: true)), [.started]).calendarMatcher)
        }
        #expect(try matcher(TextPattern(mode: .contains, value: "x")).titleContains == "x")
        #expect(try matcher(TextPattern(mode: .equals, value: "a.b")).titleRegex == "^a\\.b$")
        #expect(try matcher(TextPattern(mode: .regex, value: "a|b")).titleRegex == "a|b")
        let none = try matcher(nil)
        #expect(none.titleContains == nil && none.titleRegex == nil)
        #expect(none.filter?.excludeAllDay == false)
    }

    /// Evaluator + detektor razem: to samo `id` (EventKit daje je całej serii), stykające się wystąpienia.
    @Test func recurringOccurrencesBackToBackFire() throws {
        let t = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let matcher = try #require(t.calendarMatcher)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = CalendarEvent(
            id: "seria", title: "Daily", start: start, end: start.addingTimeInterval(1800), calendar: "c")
        let second = CalendarEvent(
            id: "seria", title: "Daily", start: first.end, end: first.end.addingTimeInterval(1800), calendar: "c")
        func state(_ now: Date, _ events: [CalendarEvent]) -> Snapshot {
            CalendarEvaluator.state(events: events, matchers: [matcher], filter: .default, now: now)
        }
        let during = state(start.addingTimeInterval(60), [first, second])
        let next = state(first.end, [first, second])
        let id1 = "seria@\(Int(start.timeIntervalSince1970))", id2 = "seria@\(Int(first.end.timeIntervalSince1970))"
        #expect(fires(t, during, next) == ["ended:\(id1):Daily", "started:\(id2):Daily"])

        // Zmiana nazwy tego samego wystąpienia nadal nie jest nowym wydarzeniem.
        let renamed = CalendarEvent(id: "seria", title: "Nowa", start: start, end: first.end, calendar: "c")
        #expect(fires(t, during, state(start.addingTimeInterval(120), [renamed])).isEmpty)
    }

    @Test func manyItemsFireSortedExitsFirst() {
        let many = trigger(
            .vpn(services: ["C", "A", "B", "D"].map { NamedRef(id: $0, name: $0) }), [.connected, .disconnected])
        #expect(fires(many, ["vpn.active": set("D", "C")], ["vpn.active": set("B", "A")]) == [
            "disconnected:C:C", "disconnected:D:D", "connected:A:A", "connected:B:B",
        ])
    }

    @Test func windowTitleModes() {
        func matched(_ mode: TextPattern.Mode, _ value: String, _ title: String) -> Bool {
            let t = trigger(.window(app: nil, title: TextPattern(mode: mode, value: value)), [.matched])
            return !fires(t, ["window.title": "-"], ["window.title": .string(title)]).isEmpty
        }
        #expect(matched(.contains, "DOC", "mój doc.txt"))
        #expect(!matched(.contains, "xyz", "mój doc.txt"))
        #expect(matched(.prefix, "MÓJ", "mój doc.txt"))
        #expect(!matched(.prefix, "doc", "mój doc.txt"))
        #expect(matched(.equals, "MÓJ DOC.TXT", "mój doc.txt"))
        #expect(!matched(.equals, "mój", "mój doc.txt"))
        #expect(matched(.regex, "^m.j .*\\.TXT$", "mój doc.txt"))
        #expect(!matched(.regex, "^doc", "mój doc.txt"))
    }

    @Test func windowWithoutAppDemandsOnlyTitle() {
        let any = trigger(.window(app: nil, title: TextPattern(mode: .contains, value: "x")), [.matched])
        #expect(any.demandedKeys == ["window.title"])
        #expect(any.sourceIDs == ["window"])
        let inApp = trigger(
            .window(app: NamedRef(id: "com.a", name: "A"), title: TextPattern(mode: .contains, value: "x")), [.matched])
        #expect(inApp.demandedKeys == ["window.title", "app.frontmost.bundle_id"])
        #expect(inApp.sourceIDs == ["window", "app"])
    }

    @Test func demandedKeysPerKind() {
        #expect(vpn.demandedKeys == ["vpn.active"])
        #expect(app.demandedKeys == ["app.running_all", "app.frontmost.bundle_id"])
        #expect(power.demandedKeys == ["power.source", "power.battery_level"])
    }
}

@Suite struct TriggerDetectorOutsideKeysTests {
    /// Zmiana lub usunięcie klucza spoza `demandedKeys` nie daje odpaleń dla żadnego rodzaju.
    @Test func keyOutsideDemandedKeysGivesNoFires() {
        let calendar = trigger(.calendar(CalendarTriggerSpec(calendars: [])), [.started, .ended])
        let triggers = [
            trigger(.vpn(services: [NamedRef(id: "1", name: "A"), NamedRef(id: "2", name: "inne")]), [.connected, .disconnected]),
            trigger(.app(apps: [NamedRef(id: "com.a", name: "A"), NamedRef(id: "inne", name: "B")], delay: .zero),
                    [.launched, .quit, .activated, .deactivated]),
            trigger(.power(batteryThreshold: 20), [.acAdapterConnected, .acAdapterDisconnected, .batteryAbove, .batteryBelow]),
            trigger(.bluetooth(devices: [NamedRef(id: "x", name: "X"), NamedRef(id: "inne", name: "Y")]), [.connected, .disconnected]),
            trigger(.window(app: nil, title: TextPattern(mode: .contains, value: "Doc")), [.matched, .unmatched]),
            calendar,
        ]
        var base: Snapshot = [
            "vpn.active": set("A"), "app.running_all": set("com.a"), "app.frontmost.bundle_id": "com.a",
            "power.source": "battery", "power.battery_level": 50, "bluetooth.addresses": set("x"),
            "window.title": "Doc",
        ]
        let calendarKey = calendar.demandedKeys.first!
        base[calendarKey] = set("1\tA")

        for t in triggers {
            for key in base.keys where !t.demandedKeys.contains(key) {
                var removed = base
                removed[key] = nil
                var replaced = base
                switch base[key] {
                case .set: replaced[key] = set("inne")
                case .int: replaced[key] = 1
                default: replaced[key] = "inne"
                }
                #expect(fires(t, base, removed).isEmpty, "\(t.kind.typeName): usunięcie \(key)")
                #expect(fires(t, base, replaced).isEmpty, "\(t.kind.typeName): zmiana \(key)")
            }
        }
    }
}

@Suite struct SystemTriggerDetectorTests {
    private func counts(_ pairs: (StateKey, Int)...) -> Snapshot { Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, .int($0.1)) }) }

    @Test func sleepAndWakeFireOnCounterGrowth() {
        let t = trigger(.sleepWake, [.sleep, .wake])
        let a = counts(("sleep.sleep_count", 0), ("sleep.wake_count", 0))
        let b = counts(("sleep.sleep_count", 1), ("sleep.wake_count", 0))
        let c = counts(("sleep.sleep_count", 1), ("sleep.wake_count", 1))
        #expect(fires(t, a, b) == ["sleep:sleep:-"])
        #expect(fires(t, b, c) == ["wake:wake:-"])
    }

    @Test func counterJumpFiresOnce() {
        let t = trigger(.sleepWake, [.wake])
        #expect(fires(t, counts(("sleep.wake_count", 0), ("sleep.sleep_count", 0)),
                      counts(("sleep.wake_count", 5), ("sleep.sleep_count", 0))) == ["wake:wake:-"])
    }

    @Test func counterNeverFiresWhenKeyMissingOnEitherSide() {
        let t = trigger(.sleepWake, [.sleep, .wake])
        let present = counts(("sleep.sleep_count", 3), ("sleep.wake_count", 3))
        #expect(fires(t, [:], present).isEmpty)       // źródło dopiero wystartowało
        #expect(fires(t, present, [:]).isEmpty)       // źródło stanęło
    }

    @Test func counterDoesNotFireWhenValueFallsOrStays() {
        let t = trigger(.session, [.login, .logout])
        let a = counts(("session.login_count", 2), ("session.logout_count", 2))
        #expect(fires(t, a, a).isEmpty)
        #expect(fires(t, a, counts(("session.login_count", 0), ("session.logout_count", 0))).isEmpty)
    }

    @Test func screenLockFlipsBothWays() {
        let t = trigger(.screenLock, [.locked, .unlocked])
        #expect(fires(t, ["screen.locked": .bool(false)], ["screen.locked": .bool(true)]) == ["locked:screen:-"])
        #expect(fires(t, ["screen.locked": .bool(true)], ["screen.locked": .bool(false)]) == ["unlocked:screen:-"])
        #expect(fires(t, ["screen.locked": .bool(true)], ["screen.locked": .bool(true)]).isEmpty)
        #expect(fires(t, [:], ["screen.locked": .bool(true)]).isEmpty)
    }

    @Test func lidOpenAndClosed() {
        let t = trigger(.lid, [.open, .closed])
        #expect(fires(t, ["lid.closed": .bool(false)], ["lid.closed": .bool(true)]) == ["closed:lid:-"])
        #expect(fires(t, ["lid.closed": .bool(true)], ["lid.closed": .bool(false)]) == ["open:lid:-"])
    }

    @Test func appearanceFiresForNewMode() {
        let t = trigger(.appearance, [.light, .dark])
        #expect(fires(t, ["appearance.mode": .string("light")], ["appearance.mode": .string("dark")]) == ["dark:appearance:dark"])
        #expect(fires(t, ["appearance.mode": .string("dark")], ["appearance.mode": .string("light")]) == ["light:appearance:light"])
        #expect(fires(t, ["appearance.mode": .string("dark")], ["appearance.mode": .string("dark")]).isEmpty)
    }

    @Test func monitorFiresPerDisplayAndHonoursSelection() {
        let any = trigger(.monitor(displays: []), [.connected, .disconnected])
        let none: Snapshot = ["monitor.connected": set()]
        let one: Snapshot = ["monitor.connected": set("A\tLG")]
        let two: Snapshot = ["monitor.connected": set("A\tLG", "B\tDell")]
        #expect(fires(any, none, one) == ["connected:A:LG"])
        #expect(fires(any, one, two) == ["connected:B:Dell"])
        #expect(fires(any, two, one) == ["disconnected:B:Dell"])
        let onlyB = trigger(.monitor(displays: [NamedRef(id: "B", name: "Dell")]), [.connected, .disconnected])
        #expect(fires(onlyB, none, two) == ["connected:B:Dell"])
    }

    @Test func monitorRenameIsNotAReconnect() {
        let t = trigger(.monitor(displays: []), [.connected, .disconnected])
        #expect(fires(t, ["monitor.connected": set("A\tStara")], ["monitor.connected": set("A\tNowa")]).isEmpty)
    }

    @Test func timeFiresOnItsOwnCounterOnly() {
        let t = trigger(.time(TimeSchedule(unit: .daily, hour: 8)), [.day])
        let key = TimeSource.key(t.timeEntry!.name)
        let other = TimeSource.key("t-inny")
        #expect(fires(t, [key: .int(0)], [key: .int(1)]) == ["day:time:-"])
        #expect(fires(t, [other: .int(0)], [other: .int(1)]).isEmpty)
    }

    @Test func timeEventFollowsUnit() {
        #expect(trigger(.time(TimeSchedule(unit: .minutes, every: 5)), [.minute]).allowedEvents == [.minute])
        #expect(trigger(.time(TimeSchedule(unit: .hours)), [.hour]).allowedEvents == [.hour])
        #expect(trigger(.time(TimeSchedule(unit: .weekly)), [.week]).allowedEvents == [.week])
    }

    @Test func demandedKeysPerKind() {
        #expect(trigger(.sleepWake, [.sleep]).demandedKeys == ["sleep.sleep_count", "sleep.wake_count"])
        #expect(trigger(.session, [.login]).demandedKeys == ["session.login_count", "session.logout_count"])
        #expect(trigger(.screenLock, [.locked]).demandedKeys == ["screen.locked"])
        #expect(trigger(.lid, [.closed]).demandedKeys == ["lid.closed"])
        #expect(trigger(.appearance, [.dark]).demandedKeys == ["appearance.mode"])
        #expect(trigger(.monitor(displays: []), [.connected]).demandedKeys == ["monitor.connected"])
        let time = trigger(.time(TimeSchedule(unit: .daily)), [.day])
        #expect(time.demandedKeys == [StateKey("time.\(time.timeEntry!.name).count")])
        #expect(Set(time.sourceIDs) == ["time"])
    }
}

@Suite struct DeviceAndStaticTriggerDetectorTests {
    private func ssid(_ name: String) -> Snapshot { ["wifi.ssid": .string(name)] }

    @Test func wifiConnectAndDisconnect() {
        let any = trigger(.wifi(networks: []), [.connected, .disconnected])
        #expect(fires(any, ssid(""), ssid("Dom")) == ["connected:Dom:Dom"])
        #expect(fires(any, ssid("Dom"), ssid("")) == ["disconnected:Dom:Dom"])
        #expect(fires(any, ssid("Dom"), ssid("Dom")).isEmpty)
    }

    @Test func wifiSwitchingNetworksFiresBothEnds() {
        let any = trigger(.wifi(networks: []), [.connected, .disconnected])
        #expect(fires(any, ssid("Dom"), ssid("Praca")) == ["disconnected:Dom:Dom", "connected:Praca:Praca"])
    }

    @Test func wifiHonoursSelectionAndMissingKey() {
        let only = trigger(.wifi(networks: [NamedRef(id: "Praca", name: "Praca")]), [.connected, .disconnected])
        #expect(fires(only, ssid("Dom"), ssid("Praca")) == ["connected:Praca:Praca"])
        #expect(fires(only, ssid(""), ssid("Dom")).isEmpty)
        #expect(fires(only, [:], ssid("Praca")).isEmpty)          // źródło dopiero wystartowało
    }

    @Test func lanAndFocusFlip() {
        #expect(fires(trigger(.lan, [.connected, .disconnected]), ["lan.connected": .bool(false)], ["lan.connected": .bool(true)]) == ["connected:lan:-"])
        #expect(fires(trigger(.focus, [.focusOn, .focusOff]), ["focus.active": .bool(true)], ["focus.active": .bool(false)]) == ["focusOff:focus:-"])
    }

    @Test func engfStateFiresOnlyOnKnownChanges() {
        let t = trigger(.engf, [.protectionOn, .protectionOff, .lockdownOn, .lockdownOff, .profileChanged, .findingAdded])
        #expect(fires(t, ["engf.active": .bool(true)], ["engf.active": .bool(false)]) == ["protectionOff:protection:-"])
        #expect(fires(t, ["engf.active": .bool(false)], ["engf.active": .bool(true)]) == ["protectionOn:protection:-"])
        #expect(fires(t, ["engf.lockdown": .bool(false)], ["engf.lockdown": .bool(true)]) == ["lockdownOn:lockdown:-"])
        #expect(fires(t, ["engf.profile": .string("Dom")], ["engf.profile": .string("Praca")]) == ["profileChanged:profile:Praca"])
        #expect(fires(t, ["engf.findings": .int(1)], ["engf.findings": .int(3)]) == ["findingAdded:findings:-"])
        #expect(fires(t, ["engf.findings": .int(3)], ["engf.findings": .int(1)]).isEmpty)
        // zamknięcie aplikacji eNGF (znikają klucze) to nie wyłączenie ochrony
        #expect(fires(t, ["engf.active": .bool(true), "engf.running": .bool(true)], ["engf.running": .bool(false)]).isEmpty)
    }

    @Test func clipboardHidesTheTextUnlessAskedAndSkipsIgnoredApps() {
        let copy = ClipboardCopy(kind: .link, appID: "x.vault", appName: "Vault", text: "https://a.pl").encoded
        let old: Snapshot = [ClipboardSource.countKey: .int(1)]
        let new: Snapshot = [ClipboardSource.countKey: .int(2), ClipboardSource.lastKey: .string(copy)]
        func clip(_ spec: ClipboardSpec) -> Trigger { trigger(.clipboard(spec), [.copied]) }
        #expect(fires(clip(ClipboardSpec()), old, new) == ["copied:clipboard:link"])
        #expect(fires(clip(ClipboardSpec(includeText: true)), old, new) == ["copied:clipboard:https://a.pl"])
        #expect(TriggerDetector.fires(for: clip(ClipboardSpec()), old: old, new: new).first?.itemLabel == "Vault")
        #expect(fires(clip(ClipboardSpec(ignoredApps: [NamedRef(id: "x.vault", name: "V")])), old, new).isEmpty)
        #expect(fires(clip(ClipboardSpec()), [:], new).isEmpty)
        #expect(fires(clip(ClipboardSpec()), new, old).isEmpty)
    }

    @Test func onlyAnEnabledTriggerMakesTheSourceReadText() {
        var t = trigger(.clipboard(ClipboardSpec(includeText: true)), [.copied])
        let enabled = t.staticSourceSignature
        #expect(t.readsClipboardText)
        t.enabled = false
        #expect(!t.readsClipboardText && t.staticSourceSignature != enabled)
    }

    @Test func reminderFiresPerNewElementAndNotWhenTheSourceStarts() throws {
        let t = trigger(.reminder(ReminderSpec()), [.due, .completed])
        let match = try #require(t.reminderMatch)
        let a = ReminderElement(key: "1@5", list: "Zakupy", title: "Mleko").encoded
        let b = ReminderElement(key: "2@6", list: "Dom", title: "Kwiaty").encoded
        let old: Snapshot = [match.dueKey: .set([a]), match.completedKey: .set([])]
        let new: Snapshot = [match.dueKey: .set([a, b]), match.completedKey: .set([a])]
        #expect(Set(fires(t, old, new)) == ["due:2@6:Kwiaty", "completed:1@5:Mleko"])
        #expect(TriggerDetector.fires(for: t, old: old, new: new).first { $0.event == .due }?.itemLabel == "Dom")
        #expect(fires(t, [:], new).isEmpty)
        #expect(fires(t, new, old).isEmpty)
        #expect(t.demandedKeys == [match.dueKey, match.completedKey] && t.sourceIDs == ["reminders"])
    }

    @Test func reminderListNameIsNotPartOfTheSourceSignature() {
        func signature(_ name: String, _ minutes: Int) -> String? {
            var t = trigger(.reminder(ReminderSpec()), [.due])
            t.id = UUID(uuidString: "5F2C0000-0000-0000-0000-000000000001")!
            t.kind = .reminder(ReminderSpec(lists: [NamedRef(id: "l1", name: name)], dayMinutes: minutes))
            return t.staticSourceSignature
        }
        #expect(signature("A", 540) == signature("B", 540))
        #expect(signature("A", 540) != signature("A", 541))
    }

    @Test func messageReceivedFiresOnTheCounterRiseForMatchingSenders() {
        let old: Snapshot = ["messages.count": .int(0)]
        let new: Snapshot = ["messages.count": .int(1), "messages.last": .string("+48500100200\tCześć, dzwonię")]
        let any = trigger(.messageReceived(MessageSpec(anySender: true)), [.received])
        #expect(fires(any, old, new) == ["received:+48500100200:Cześć, dzwonię"])
        // numer zapisany z odstępami i myślnikami, a także bez kierunkowego, pasuje do numeru z bazy
        for id in ["+48 500-100-200", "500100200", "(+48) 500 100 200"] {
            let chosen = trigger(.messageReceived(MessageSpec(senders: [NamedRef(id: id, name: "Ania")])), [.received])
            #expect(fires(chosen, old, new) == ["received:+48500100200:Cześć, dzwonię"], "\(id)")
        }
        let other = trigger(.messageReceived(MessageSpec(senders: [NamedRef(id: "+48600000000", name: "Ktoś")])), [.received])
        #expect(fires(other, old, new).isEmpty)
        // zbyt krótki wspólny sufiks to nie ten sam numer
        let shortTail = trigger(.messageReceived(MessageSpec(senders: [NamedRef(id: "200", name: "x")])), [.received])
        #expect(fires(shortTail, old, new).isEmpty)
    }

    @Test func messageReceivedMatchesEmailsIgnoringCaseAndFragmentsByTilde() {
        let old: Snapshot = ["messages.count": .int(4)]
        let new: Snapshot = ["messages.count": .int(5), "messages.last": .string("Ania@Example.com\thej")]
        let exact = trigger(.messageReceived(MessageSpec(senders: [NamedRef(id: "ania@example.COM", name: "Ania")])), [.received])
        #expect(fires(exact, old, new) == ["received:Ania@Example.com:hej"])
        let fragment = trigger(.messageReceived(MessageSpec(senders: [NamedRef(id: "~example.com", name: "Domena")])), [.received])
        #expect(fires(fragment, old, new) == ["received:Ania@Example.com:hej"])
    }

    @Test func messageReceivedCanFilterByTextAndNeverFiresWithoutAnyChosenSender() {
        let old: Snapshot = ["messages.count": .int(0)]
        let new: Snapshot = ["messages.count": .int(1), "messages.last": .string("a@x.pl\tPilne: oddzwoń")]
        let urgent = trigger(.messageReceived(MessageSpec(anySender: true, text: TextPattern(mode: .contains, value: "pilne"))), [.received])
        #expect(fires(urgent, old, new) == ["received:a@x.pl:Pilne: oddzwoń"])
        let boring = trigger(.messageReceived(MessageSpec(anySender: true, text: TextPattern(mode: .contains, value: "obiad"))), [.received])
        #expect(fires(boring, old, new).isEmpty)
        // brak wskazanych nadawców i brak „każdy nadawca” nie odpala nic (bezpieczny domyślny stan)
        #expect(fires(trigger(.messageReceived(MessageSpec()), [.received]), old, new).isEmpty)
    }

    @Test func messageReceivedFiresOncePerBatchAndNotOnStartOrDecrease() {
        let any = trigger(.messageReceived(MessageSpec(anySender: true)), [.received])
        let last: StateValue = .string("a@x.pl\tx")
        #expect(fires(any, ["messages.count": .int(0)], ["messages.count": .int(3), "messages.last": last]).count == 1)
        #expect(fires(any, [:], ["messages.count": .int(0)]).isEmpty)                            // źródło dopiero wystartowało
        #expect(fires(any, ["messages.count": .int(5)], ["messages.count": .int(0)]).isEmpty)    // restart źródła zeruje licznik
        #expect(fires(any, ["messages.count": .int(2)], ["messages.count": .int(2), "messages.last": last]).isEmpty)
    }

    @Test func usbVolumeCameraAreDeviceSets() {
        let usb = trigger(.usb(devices: []), [.connected, .disconnected])
        #expect(fires(usb, ["usb.devices": set()], ["usb.devices": set("05ac:12a8\tiPhone")]) == ["connected:05ac:12a8:iPhone"])
        let vol = trigger(.volume(volumes: [NamedRef(id: "UUID-1", name: "Backup")]), [.connected, .disconnected])
        #expect(fires(vol, ["volume.mounted": set()], ["volume.mounted": set("UUID-1\tBackup", "UUID-2\tInny")]) == ["connected:UUID-1:Backup"])
        #expect(fires(vol, ["volume.mounted": set("UUID-1\tBackup")], ["volume.mounted": set()]) == ["disconnected:UUID-1:Backup"])
        let camera = trigger(.camera(cameras: []), [.on, .off])
        #expect(fires(camera, ["camera.running": set()], ["camera.running": set("uid\tFaceTime")]) == ["on:uid:FaceTime"])
        #expect(fires(camera, ["camera.running": set("uid\tFaceTime")], ["camera.running": set()]) == ["off:uid:FaceTime"])
    }

    @Test func audioFlipsPlayingAndRecordingIndependently() {
        let t = trigger(.audio(minPlaying: .zero), [.startPlaying, .stopPlaying, .startRecording, .stopRecording])
        let idle: Snapshot = ["audio.playing": .bool(false), "audio.recording": .bool(false)]
        let both: Snapshot = ["audio.playing": .bool(true), "audio.recording": .bool(true)]
        #expect(fires(t, idle, both) == ["startPlaying:playing:-", "startRecording:recording:-"])
        #expect(fires(t, both, idle) == ["stopPlaying:playing:-", "stopRecording:recording:-"])
        #expect(fires(t, idle, ["audio.playing": .bool(true), "audio.recording": .bool(false)]) == ["startPlaying:playing:-"])
    }

    @Test func sunHotkeyAndFolderUseTheirOwnKeys() {
        let sun = trigger(.sun(SunSpec(event: .sunset)), [.sunset])
        let sunKey = TimeSource.key(sun.staticSourceName!, source: "sun")
        #expect(fires(sun, [sunKey: .int(0)], [sunKey: .int(1)]) == ["sunset:sun:-"])
        #expect(sun.demandedKeys == [sunKey])

        let hotkey = trigger(.hotkey(HotKey(keyCode: 40, modifiers: HotKey.command, label: "⌘K")), [.pressed])
        let hotKey = HotkeyKeys.count(hotkey.staticSourceName!)
        #expect(fires(hotkey, [hotKey: .int(3)], [hotKey: .int(4)]) == ["pressed:hotkey:-"])
        #expect(fires(hotkey, [hotKey: .int(3)], [hotKey: .int(3)]).isEmpty)

        let folder = trigger(.folder(path: "/tmp/x"), [.added, .modified, .removed])
        let folderKey = FolderKeys.last(folder.staticSourceName!)
        let first = FolderKeys.encode(sequence: 0, changes: [])
        let second = FolderKeys.encode(sequence: 1, changes: [
            .init(path: "/tmp/x/a.txt", kind: .added), .init(path: "/tmp/x/b.txt", kind: .modified), .init(path: "/tmp/x/c.txt", kind: .removed)])
        #expect(fires(folder, [folderKey: .string(first)], [folderKey: .string(second)]) == [
            "added:/tmp/x/a.txt:/tmp/x/a.txt", "modified:/tmp/x/b.txt:/tmp/x/b.txt", "removed:/tmp/x/c.txt:/tmp/x/c.txt",
        ])
        #expect(fires(folder, [:], [folderKey: .string(second)]).isEmpty)
    }

    @Test func folderOnlyFiresSelectedEvents() {
        let folder = trigger(.folder(path: "/tmp/x"), [.added])
        let key = FolderKeys.last(folder.staticSourceName!)
        let batch = FolderKeys.encode(sequence: 1, changes: [.init(path: "/tmp/x/a", kind: .added), .init(path: "/tmp/x/b", kind: .removed)])
        #expect(fires(folder, [key: .string(FolderKeys.encode(sequence: 0, changes: []))], [key: .string(batch)]) == ["added:/tmp/x/a:/tmp/x/a"])
    }

    @Test func aLargeFolderBatchFiresOnceWithAllPaths() {
        let folder = trigger(.folder(path: "/tmp/x"), [.added, .removed])
        let key = FolderKeys.last(folder.staticSourceName!)
        let many = (0...TriggerDetector.maxSeparateFolderFires).map { FolderKeys.Change(path: "/tmp/x/\($0)", kind: .added) }
        let batch = FolderKeys.encode(sequence: 1, changes: many + [.init(path: "/tmp/x/old", kind: .removed)])
        let result = fires(folder, [key: .string(FolderKeys.encode(sequence: 0, changes: []))], [key: .string(batch)])
        #expect(result.count == 2)
        #expect(result[0] == "added:batch:added:" + many.map(\.path).joined(separator: "\n"))
        #expect(result[1] == "removed:/tmp/x/old:/tmp/x/old")                // mała grupa nadal osobno
    }

    @Test func staticSignatureChangesWithSpecificationOnly() {
        var folder = trigger(.folder(path: "/tmp/x"), [.added])
        let before = folder.staticSourceSignature
        folder.defaultAction = TriggerAction(shortcut: ShortcutRef(name: "Inny"))
        #expect(folder.staticSourceSignature == before)                       // sama akcja nie wymienia źródła
        folder.kind = .folder(path: "/tmp/y")
        #expect(folder.staticSourceSignature != before)
        #expect(trigger(.vpn(services: []), [.connected]).staticSourceSignature == nil)
    }

    @Test func folderKeyRoundTripsAndRejectsGarbage() {
        let changes = [FolderKeys.Change(path: "/a/b \"c\".txt", kind: .added), .init(path: "/ą/ł", kind: .removed)]
        let value = FolderKeys.encode(sequence: 7, changes: changes)
        #expect(FolderKeys.parse(value)?.sequence == 7)
        #expect(FolderKeys.parse(value)?.changes == changes)
        #expect(FolderKeys.parse("nie-liczba\t[]") == nil)
        #expect(FolderKeys.parse("1\tnie-json") == nil)
        #expect(FolderKeys.parse("bez-taba") == nil)
    }

    @Test func allowedEventsOfEveryNewKind() {
        #expect(trigger(.wifi(networks: []), [.connected]).allowedEvents == [.connected, .disconnected])
        #expect(trigger(.focus, [.focusOn]).allowedEvents == [.focusOn, .focusOff])
        #expect(trigger(.sun(SunSpec(event: .sunrise)), [.sunrise]).allowedEvents == [.sunrise])
        #expect(trigger(.audio(minPlaying: .zero), [.startPlaying]).allowedEvents.count == 4)
        #expect(trigger(.camera(cameras: []), [.on]).allowedEvents == [.on, .off])
        #expect(trigger(.folder(path: "/x"), [.added]).allowedEvents == [.added, .modified, .removed])
        #expect(trigger(.hotkey(HotKey(keyCode: 0, modifiers: 1, label: "⌘A")), [.pressed]).allowedEvents == [.pressed])
    }
}

@Suite struct Stage5TriggerDetectorTests {
    private func track(_ title: String, artist: String = "Artysta", album: String = "Album", genre: String = "Jazz") -> StateValue {
        .string(MusicTrack(title: title, artist: artist, album: album, genre: genre).encoded)
    }

    private func music(_ field: MusicField, _ value: String, mode: TextPattern.Mode = .contains) -> Trigger {
        trigger(.music(MusicSpec(field: field, pattern: TextPattern(mode: mode, value: value))), [.trackStarted, .trackStopped])
    }

    @Test func musicFiresWhenMatchingTrackStartsAndStops() {
        let t = music(.genre, "jazz")
        let silence: Snapshot = ["music.track": .string("")]
        #expect(fires(t, silence, ["music.track": track("Autumn Leaves", artist: "Miles")]) == ["trackStarted:music:Autumn Leaves — Miles"])
        #expect(fires(t, ["music.track": track("Autumn Leaves", artist: "Miles")], silence) == ["trackStopped:music:Autumn Leaves — Miles"])
        #expect(fires(t, silence, ["music.track": track("X", genre: "Rock")]).isEmpty)
    }

    @Test func musicTrackChangeBetweenMatchingTracksFiresBoth() {
        let t = music(.artist, "miles")
        #expect(fires(t, ["music.track": track("A", artist: "Miles")], ["music.track": track("B", artist: "Miles")])
                == ["trackStopped:music:A — Miles", "trackStarted:music:B — Miles"])
    }

    @Test func musicNonMatchingToMatchingStartsOnly() {
        let t = music(.title, "blue", mode: .prefix)
        #expect(fires(t, ["music.track": track("Red")], ["music.track": track("Blue in Green")]) == ["trackStarted:music:Blue in Green — Artysta"])
    }

    @Test func musicSamePlayingTrackDoesNotRefire() {
        let t = music(.title, "a")
        #expect(fires(t, ["music.track": track("A")], ["music.track": track("A")]).isEmpty)
        #expect(fires(t, [:], ["music.track": track("A")]).isEmpty)              // źródło dopiero wystartowało
    }

    @Test func activityCountersFireIndependently() {
        let t = trigger(.activity, [.userAway, .userReturn, .spaceChanged, .screensSleep, .screensWake])
        func state(_ a: Int, _ r: Int, _ sp: Int, _ ss: Int, _ sw: Int) -> Snapshot {
            ["activity.away_count": .int(a), "activity.return_count": .int(r), "activity.space_count": .int(sp),
             "activity.screens_sleep_count": .int(ss), "activity.screens_wake_count": .int(sw)]
        }
        #expect(fires(t, state(0, 0, 0, 0, 0), state(1, 0, 0, 0, 0)) == ["userAway:activity:-"])
        #expect(fires(t, state(1, 0, 0, 0, 0), state(1, 1, 1, 0, 0)) == ["userReturn:activity:-", "spaceChanged:activity:-"])
        #expect(fires(t, state(1, 1, 1, 0, 0), state(1, 1, 1, 1, 1)) == ["screensSleep:activity:-", "screensWake:activity:-"])
        #expect(fires(t, [:], state(5, 5, 5, 5, 5)).isEmpty)
    }

    @Test func mouseFiresOnItsOwnCounter() {
        let t = trigger(.mouse(MouseMatch(button: 2)), [.clicked])
        let key = MouseSource.key(t.staticSourceName!)
        #expect(fires(t, [key: .int(0)], [key: .int(1)]) == ["clicked:mouse:-"])
        #expect(fires(t, [MouseSource.key("t-inny"): .int(0)], [MouseSource.key("t-inny"): .int(1)]).isEmpty)
    }

    @Test func captureKindsUseTheRightKeys() {
        func state(camera: Bool?, microphone: Bool?) -> Snapshot {
            var s: Snapshot = [:]
            if let camera { s["camera.running"] = camera ? set("uid\tFaceTime") : set() }
            if let microphone { s["audio.recording"] = .bool(microphone) }
            return s
        }
        let camera = trigger(.capture(.camera), [.on, .off])
        let mic = trigger(.capture(.microphone), [.on, .off])
        let either = trigger(.capture(.either), [.on, .off])
        #expect(fires(camera, state(camera: false, microphone: nil), state(camera: true, microphone: nil)) == ["on:capture:-"])
        #expect(fires(mic, state(camera: nil, microphone: true), state(camera: nil, microphone: false)) == ["off:capture:-"])
        #expect(fires(camera, state(camera: false, microphone: false), state(camera: false, microphone: true)).isEmpty)
        // „Kamera lub mikrofon”: drugie urządzenie włączone przy pierwszym już działającym nie jest nowym zdarzeniem.
        #expect(fires(either, state(camera: false, microphone: false), state(camera: true, microphone: false)) == ["on:capture:-"])
        #expect(fires(either, state(camera: true, microphone: false), state(camera: true, microphone: true)).isEmpty)
        #expect(fires(either, state(camera: true, microphone: true), state(camera: false, microphone: true)).isEmpty)
        #expect(fires(either, state(camera: false, microphone: true), state(camera: false, microphone: false)) == ["off:capture:-"])
        #expect(fires(either, state(camera: nil, microphone: false), state(camera: true, microphone: false)).isEmpty)   // brak klucza
    }

    @Test func networkInterfacesFlipTheirOwnKey() {
        for (interface, key) in [(NetworkInterfaceKind.internet, "net.internet"), (.wifi, "net.wifi"), (.ethernet, "net.ethernet"),
                                 (.cellular, "net.cellular"), (.loopback, "net.loopback")] {
            let t = trigger(.network(interface), [.connected, .disconnected])
            #expect(fires(t, [StateKey(key): .bool(false)], [StateKey(key): .bool(true)]) == ["connected:net:-"], "\(interface)")
            #expect(fires(t, [StateKey(key): .bool(true)], [StateKey(key): .bool(false)]) == ["disconnected:net:-"], "\(interface)")
            #expect(t.demandedKeys == [StateKey(key)])
        }
    }

    @Test func idleFlipsItsOwnKey() {
        let t = trigger(.idle(threshold: .seconds(600)), [.idle, .returned])
        let key = IdleSource.key(t.staticSourceName!)
        #expect(fires(t, [key: .bool(false)], [key: .bool(true)]) == ["idle:idle:-"])
        #expect(fires(t, [key: .bool(true)], [key: .bool(false)]) == ["returned:idle:-"])
        #expect(fires(t, [:], [key: .bool(true)]).isEmpty)
    }

    @Test func displayCountCrossesThreshold() {
        let t = trigger(.displayCount(minimum: 2), [.connected, .disconnected])
        let one: Snapshot = ["monitor.connected": set("A\tWbudowany")]
        let two: Snapshot = ["monitor.connected": set("A\tWbudowany", "B\tLG")]
        let three: Snapshot = ["monitor.connected": set("A\tW", "B\tLG", "C\tDell")]
        #expect(fires(t, one, two) == ["connected:displays:2"])
        #expect(fires(t, two, three).isEmpty)
        #expect(fires(t, three, one) == ["disconnected:displays:1"])
        #expect(fires(t, [:], two).isEmpty)
    }

    private func output(_ uid: String, _ name: String, _ transport: String) -> StateValue {
        .string(AudioOutputInfo(uid: uid, name: name, transport: transport).encoded)
    }

    @Test func audioOutputByKind() {
        let headphones = trigger(.audioOutput(AudioOutputSpec(kind: .headphones)), [.connected, .disconnected])
        let speakers = output("spk", "Głośniki", "builtin")
        let jack = output("spk", "Głośniki", "headphones")
        #expect(fires(headphones, ["audio.output": speakers], ["audio.output": jack]) == ["connected:spk:Głośniki"])
        #expect(fires(headphones, ["audio.output": jack], ["audio.output": speakers]) == ["disconnected:spk:Głośniki"])
        #expect(fires(headphones, ["audio.output": speakers], ["audio.output": speakers]).isEmpty)
        let bluetooth = trigger(.audioOutput(AudioOutputSpec(kind: .bluetooth)), [.connected, .disconnected])
        #expect(fires(bluetooth, ["audio.output": speakers], ["audio.output": output("bt", "AirPods", "bluetooth")]) == ["connected:bt:AirPods"])
    }

    @Test func audioOutputSpecificDevicesOverrideKind() {
        let t = trigger(.audioOutput(AudioOutputSpec(kind: .headphones, devices: [NamedRef(id: "bt", name: "AirPods")])), [.connected, .disconnected])
        #expect(fires(t, ["audio.output": output("spk", "Głośniki", "headphones")], ["audio.output": output("bt", "AirPods", "bluetooth")]) == ["connected:bt:AirPods"])
        #expect(fires(t, ["audio.output": output("spk", "Głośniki", "builtin")], ["audio.output": output("spk2", "Inny", "headphones")]).isEmpty)
    }

    @Test func audioOutputAnySwitchFiresBothEnds() {
        let t = trigger(.audioOutput(AudioOutputSpec(kind: .any)), [.connected, .disconnected])
        #expect(fires(t, ["audio.output": output("a", "A", "usb")], ["audio.output": output("b", "B", "bluetooth")])
                == ["disconnected:a:A", "connected:b:B"])
        #expect(fires(t, ["audio.output": .string("")], ["audio.output": output("a", "A", "usb")]) == ["connected:a:A"])
        #expect(fires(t, [:], ["audio.output": output("a", "A", "usb")]).isEmpty)
    }

    @Test func usbCategoryEntryMatchesAndDropsCategoryFromDetail() {
        let t = trigger(.usb(devices: [NamedRef(id: "@mouse", name: "Kategoria: Mysz")]), [.connected, .disconnected])
        let new: Snapshot = ["usb.devices": set("1:2\tMysz BT 3\tmouse", "3:4\tKlawa\tkeyboard")]
        #expect(fires(t, ["usb.devices": set()], new) == ["connected:1:2:Mysz BT 3"])
    }

    @Test func pressureCrossesLevelBothWays() {
        let thermal = trigger(.pressure(PressureSpec(metric: .thermal, level: 2)), [.thresholdReached, .thresholdCleared])
        #expect(fires(thermal, ["system.thermal": .int(1)], ["system.thermal": .int(2)]) == ["thresholdReached:pressure:2"])
        #expect(fires(thermal, ["system.thermal": .int(2)], ["system.thermal": .int(3)]).isEmpty)
        #expect(fires(thermal, ["system.thermal": .int(3)], ["system.thermal": .int(1)]) == ["thresholdCleared:pressure:1"])
        let memory = trigger(.pressure(PressureSpec(metric: .memory, level: 1)), [.thresholdReached])
        #expect(fires(memory, ["system.memory_pressure": .int(0)], ["system.memory_pressure": .int(2)]) == ["thresholdReached:pressure:2"])
        #expect(fires(memory, ["system.thermal": .int(0)], ["system.thermal": .int(3)]).isEmpty)
        #expect(memory.demandedKeys == ["system.memory_pressure"])
    }

    @Test func nameFragmentMatchesDevicesWithoutIds() {
        let t = trigger(.volume(volumes: [NamedRef(id: "~backup", name: "Nazwa zawiera „backup”")]), [.connected, .disconnected])
        let none: Snapshot = ["volume.mounted": set()]
        #expect(fires(t, none, ["volume.mounted": set("U1\tMy Backup 2026", "U2\tInny")]) == ["connected:U1:My Backup 2026"])
        #expect(fires(t, ["volume.mounted": set("U1\tMy Backup 2026")], none) == ["disconnected:U1:My Backup 2026"])
        let mixed = trigger(.usb(devices: [NamedRef(id: "05ac:12a8", name: "iPhone"), NamedRef(id: "~dock", name: "x")]), [.connected])
        #expect(fires(mixed, ["usb.devices": set()], ["usb.devices": set("05ac:12a8\tiPhone", "1:2\tMy Dock", "3:4\tMysz")])
                == ["connected:05ac:12a8:iPhone", "connected:1:2:My Dock"])
        let empty = trigger(.volume(volumes: [NamedRef(id: "~", name: "pusty")]), [.connected])
        #expect(fires(empty, none, ["volume.mounted": set("U1\tX")]).isEmpty)       // pusty wzorzec nie łapie wszystkiego
    }

    @Test func staticSignaturesCoverMouseAndIdle() {
        var mouse = trigger(.mouse(MouseMatch(button: 2)), [.clicked])
        let before = mouse.staticSourceSignature
        mouse.kind = .mouse(MouseMatch(button: 2, modifiers: HotKey.option))
        #expect(mouse.staticSourceSignature != before)
        var idle = trigger(.idle(threshold: .seconds(600)), [.idle])
        let idleBefore = idle.staticSourceSignature
        idle.defaultAction = TriggerAction(shortcut: ShortcutRef(name: "Inny"))
        #expect(idle.staticSourceSignature == idleBefore)
        idle.kind = .idle(threshold: .seconds(900))
        #expect(idle.staticSourceSignature != idleBefore)
    }

    @Test func allowedEventsOfStage5Kinds() {
        #expect(trigger(.music(MusicSpec(field: .title, pattern: TextPattern(mode: .contains, value: "x"))), [.trackStarted]).allowedEvents == [.trackStarted, .trackStopped])
        #expect(trigger(.activity, [.userAway]).allowedEvents.count == 5)
        #expect(trigger(.mouse(MouseMatch(button: 0)), [.clicked]).allowedEvents == [.clicked])
        #expect(trigger(.capture(.either), [.on]).allowedEvents == [.on, .off])
        #expect(trigger(.idle(threshold: .seconds(60)), [.idle]).allowedEvents == [.idle, .returned])
        #expect(trigger(.pressure(PressureSpec(metric: .thermal, level: 1)), [.thresholdReached]).allowedEvents == [.thresholdReached, .thresholdCleared])
    }
}
