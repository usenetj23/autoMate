import Foundation
import AutoMateCore
import AutoMateSources

/// Pojedyncze odpalenie wyzwalacza dla jednego elementu (VPN, wydarzenie, aplikacja...).
public struct TriggerFire: Sendable, Equatable {
    public let triggerID: UUID
    public let event: TriggerEvent
    public let itemID: String
    public let detail: String?
    /// Tekst tokenu `{item}`, gdy `itemID` to techniczny identyfikator (np. przypomnienia); `nil` = `itemID`.
    public let itemLabel: String?

    public init(triggerID: UUID, event: TriggerEvent, itemID: String, detail: String?, itemLabel: String? = nil) {
        self.itemLabel = itemLabel
        self.triggerID = triggerID
        self.event = event
        self.itemID = itemID
        self.detail = detail
    }
}

/// Czyste funkcje: różnica dwóch migawek stanu → odpalenia per element.
public enum TriggerDetector {
    private typealias Snapshot = [StateKey: StateValue]

    /// Tylko zdarzenia z `trigger.events`; najpierw „wyjścia”, potem „wejścia”, elementy posortowane.
    public static func fires(
        for trigger: Trigger, old: [StateKey: StateValue], new: [StateKey: StateValue]
    ) -> [TriggerFire] {
        var exits: [Candidate] = []
        var entries: [Candidate] = []
        switch trigger.kind {
        case .vpn(let services):
            let names = Dictionary(services.map { ($0.name, $0.name) }, uniquingKeysWith: { a, _ in a })
            appeared(old, new, "vpn.active", into: &entries, .connected, names)
            appeared(new, old, "vpn.active", into: &exits, .disconnected, names)
        case .calendar:
            guard let matcher = trigger.calendarMatcher else { break }
            let key = CalendarEvaluator.key(matcher, "events")
            let started = added(old[key], new[key]).map { split($0, .started) }
            let ended = added(new[key], old[key]).map { split($0, .ended) }
            // Zmiana tytułu trwającego wydarzenia (to samo id po obu stronach) nie jest nowym wydarzeniem.
            let renamed = Set(started.map(\.itemID)).intersection(ended.map(\.itemID))
            entries += started.filter { !renamed.contains($0.itemID) }
            exits += ended.filter { !renamed.contains($0.itemID) }
        case .app(let apps, _):
            let names = Dictionary(apps.map { ($0.id, $0.id) }, uniquingKeysWith: { a, _ in a })
            // `running_all`: lista wyboru oferuje też aplikacje bez ikony w Docku (paski menu, agenci).
            appeared(old, new, "app.running_all", into: &entries, .launched, names)
            appeared(new, old, "app.running_all", into: &exits, .quit, names)
            // Źródło musi być aktywne po obu stronach, inaczej start/stop źródła dałby fałszywe zdarzenia.
            let front: StateKey = "app.frontmost.bundle_id"
            guard old["app.running_all"] != nil, new["app.running_all"] != nil else { break }
            if let before = string(old[front]), before != string(new[front]), names[before] != nil {
                exits.append(Candidate(.deactivated, before, before))
            }
            if let after = string(new[front]), after != string(old[front]), names[after] != nil {
                entries.append(Candidate(.activated, after, after))
            }
        case .power(let threshold):
            power(threshold, old, new, &exits, &entries)
        case .bluetooth(let devices):
            let names = Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            appeared(old, new, "bluetooth.addresses", into: &entries, .connected, names)
            appeared(new, old, "bluetooth.addresses", into: &exits, .disconnected, names)
        case .window(let app, let title):
            let before = windowMatch(app, title, old)
            let after = windowMatch(app, title, new)
            if before == nil, let after { entries.append(Candidate(.matched, "window", after)) }
            if after == nil, let before { exits.append(Candidate(.unmatched, "window", before)) }
        case .sleepWake:
            counter(old, new, SystemStateKeys.sleepCount, .sleep, "sleep", into: &entries)
            counter(old, new, SystemStateKeys.wakeCount, .wake, "wake", into: &entries)
        case .session:
            counter(old, new, SystemStateKeys.loginCount, .login, "login", into: &entries)
            counter(old, new, SystemStateKeys.logoutCount, .logout, "logout", into: &entries)
        case .time(let schedule):
            guard let name = trigger.timeEntry?.name else { break }
            counter(old, new, TimeSource.key(name), schedule.unit.event, "time", into: &entries)
        case .screenLock:
            flip(old, new, SystemStateKeys.screenLocked, "screen", on: .locked, off: .unlocked, into: &entries)
        case .lid:
            flip(old, new, SystemStateKeys.lidClosed, "lid", on: .closed, off: .open, into: &entries)
        case .appearance:
            if let before = string(old[SystemStateKeys.appearanceMode]), let after = string(new[SystemStateKeys.appearanceMode]),
               before != after {
                entries.append(Candidate(after == "dark" ? .dark : .light, "appearance", after))
            }
        case .monitor(let displays):
            deviceSet(old, new, SystemStateKeys.monitors, Set(displays.map(\.id)), .connected, .disconnected, &exits, &entries)
        case .usb(let devices):
            deviceSet(old, new, SystemStateKeys.usbDevices, Set(devices.map(\.id)), .connected, .disconnected, &exits, &entries)
        case .engf:
            flip(old, new, EngfKeys.active, "protection", on: .protectionOn, off: .protectionOff, into: &entries)
            flip(old, new, EngfKeys.lockdown, "lockdown", on: .lockdownOn, off: .lockdownOff, into: &entries)
            counter(old, new, EngfKeys.findings, .findingAdded, "findings", into: &entries)
            if let before = string(old[EngfKeys.profile]), let after = string(new[EngfKeys.profile]), before != after {
                entries.append(Candidate(.profileChanged, "profile", after))
            }
        case .messageReceived(let spec):
            // jedno odpalenie na partię (jak inne liczniki); filtr nadawcy i treści działa na ostatniej wiadomości partii
            if let before = int(old[MessagesSource.countKey]), let after = int(new[MessagesSource.countKey]), after > before,
               case .string(let encoded)? = new[MessagesSource.lastKey] {
                let message = MessagesSource.decode(encoded)
                if spec.matches(sender: message.sender, text: message.text) {
                    entries.append(Candidate(.received, message.sender, message.text))
                }
            }
        case .reminder:
            guard let match = trigger.reminderMatch else { break }
            entries += reminders(old, new, match.dueKey, .due) + reminders(old, new, match.completedKey, .completed)
        case .clipboard(let spec):
            if let before = int(old[ClipboardSource.countKey]), let after = int(new[ClipboardSource.countKey]), after > before,
               let copy = string(new[ClipboardSource.lastKey]).flatMap(ClipboardCopy.decode),
               !spec.ignoredApps.contains(where: { $0.id == copy.appID }) {
                let text = spec.includeText ? copy.text : nil
                entries.append(Candidate(.copied, "clipboard", text ?? copy.kind.rawValue, label: copy.appName))
            }
        case .volume(let volumes):
            deviceSet(old, new, SystemStateKeys.volumes, Set(volumes.map(\.id)), .connected, .disconnected, &exits, &entries)
        case .camera(let cameras):
            deviceSet(old, new, SystemStateKeys.camerasRunning, Set(cameras.map(\.id)), .on, .off, &exits, &entries)
        case .wifi(let networks):
            let wanted = Set(networks.map(\.id))
            // Pusty SSID = brak połączenia; klucz jest obecny, dopóki źródło działa.
            if let before = string(old[SystemStateKeys.wifiSSID]), let after = string(new[SystemStateKeys.wifiSSID]), before != after {
                let pick = { (ssid: String) in !ssid.isEmpty && (wanted.isEmpty || wanted.contains(ssid)) }
                if pick(before) { exits.append(Candidate(.disconnected, before, before)) }
                if pick(after) { entries.append(Candidate(.connected, after, after)) }
            }
        case .lan:
            flip(old, new, SystemStateKeys.lanConnected, "lan", on: .connected, off: .disconnected, into: &entries)
        case .focus:
            flip(old, new, SystemStateKeys.focusActive, "focus", on: .focusOn, off: .focusOff, into: &entries)
        case .audio:
            flip(old, new, SystemStateKeys.audioPlaying, "playing", on: .startPlaying, off: .stopPlaying, into: &entries)
            flip(old, new, SystemStateKeys.audioRecording, "recording", on: .startRecording, off: .stopRecording, into: &entries)
        case .sun(let spec):
            guard let name = trigger.staticSourceName else { break }
            counter(old, new, TimeSource.key(name, source: "sun"), spec.event == .sunrise ? .sunrise : .sunset, "sun", into: &entries)
        case .hotkey:
            guard let name = trigger.staticSourceName else { break }
            counter(old, new, HotkeyKeys.count(name), .pressed, "hotkey", into: &entries)
        case .music(let spec):
            if case .string(let before)? = old[SystemStateKeys.musicTrack], case .string(let after)? = new[SystemStateKeys.musicTrack] {
                let was = musicLabel(spec, before), now = musicLabel(spec, after)
                if was != now {
                    if let was { exits.append(Candidate(.trackStopped, "music", was)) }
                    if let now { entries.append(Candidate(.trackStarted, "music", now)) }
                }
            }
        case .activity:
            counter(old, new, SystemStateKeys.awayCount, .userAway, "activity", into: &entries)
            counter(old, new, SystemStateKeys.returnCount, .userReturn, "activity", into: &entries)
            counter(old, new, SystemStateKeys.spaceCount, .spaceChanged, "activity", into: &entries)
            counter(old, new, SystemStateKeys.screensSleepCount, .screensSleep, "activity", into: &entries)
            counter(old, new, SystemStateKeys.screensWakeCount, .screensWake, "activity", into: &entries)
        case .mouse:
            guard let name = trigger.staticSourceName else { break }
            counter(old, new, MouseSource.key(name), .clicked, "mouse", into: &entries)
        case .capture(let capture):
            if let before = captureActive(capture, old), let after = captureActive(capture, new), before != after {
                entries.append(Candidate(after ? .on : .off, "capture", nil))
            }
        case .network(let interface):
            flip(old, new, Trigger.networkKey(interface), "net", on: .connected, off: .disconnected, into: &entries)
        case .idle:
            guard let name = trigger.staticSourceName else { break }
            flip(old, new, IdleSource.key(name), "idle", on: .idle, off: .returned, into: &entries)
        case .displayCount(let minimum):
            if case .set(let before)? = old[SystemStateKeys.monitors], case .set(let after)? = new[SystemStateKeys.monitors],
               (before.count >= minimum) != (after.count >= minimum) {
                entries.append(Candidate(after.count >= minimum ? .connected : .disconnected, "displays", "\(after.count)"))
            }
        case .audioOutput(let spec):
            if case .string(let before)? = old[SystemStateKeys.audioOutput], case .string(let after)? = new[SystemStateKeys.audioOutput] {
                let was = AudioOutputInfo.decode(before).flatMap { matches(spec, $0) ? $0 : nil }
                let now = AudioOutputInfo.decode(after).flatMap { matches(spec, $0) ? $0 : nil }
                if was?.uid != now?.uid {
                    if let was { exits.append(Candidate(.disconnected, was.uid, was.name)) }
                    if let now { entries.append(Candidate(.connected, now.uid, now.name)) }
                }
            }
        case .pressure(let spec):
            let key = spec.metric == .thermal ? SystemStateKeys.thermalLevel : SystemStateKeys.memoryPressure
            if let before = int(old[key]), let after = int(new[key]), (before >= spec.level) != (after >= spec.level) {
                entries.append(Candidate(after >= spec.level ? .thresholdReached : .thresholdCleared, "pressure", "\(after)"))
            }
        case .intermezzo:
            flip(old, new, IntermezzoSource.breakKey, "break", on: .breakBegan, off: .breakFinished, into: &entries)
            flip(old, new, IntermezzoSource.awakeKey, "awake", on: .awakeOn, off: .awakeOff, into: &entries)
            // Dalsze zdarzenia wymagają opublikowanego stanu Intermezzo (klucze nie istnieją przy starym odczycie z zewnątrz,
            // a brak klucza po którejkolwiek stronie nie odpala niczego).
            flip(old, new, IntermezzoKeys.meeting, "meeting", on: .meetingBegan, off: .meetingEnded, into: &entries)
            flip(old, new, IntermezzoKeys.workZone, "zone", on: .zoneEntered, off: .zoneLeft, into: &entries)
            flip(old, new, IntermezzoKeys.focus, "focus", on: .focusOn, off: .focusOff, into: &entries)
            flip(old, new, IntermezzoKeys.away, "away", on: .awayBegan, off: .awayEnded, into: &entries)
            flip(old, new, IntermezzoKeys.screenLocked, "locked", on: .locked, off: .unlocked, into: &entries)
            flip(old, new, IntermezzoKeys.vpn, "vpn", on: .vpnConnected, off: .vpnDisconnected, into: &entries)
            if case .string(let before)? = old[IntermezzoKeys.timer], case .string(let after)? = new[IntermezzoKeys.timer], before != after {
                if after == "paused" { entries.append(Candidate(.timerPaused, "timer", nil)) }
                if before == "paused" { entries.append(Candidate(.timerResumed, "timer", nil)) }
            }
            counter(old, new, IntermezzoKeys.breaksCompleted, .breakCompleted, "breaks", into: &entries)
            counter(old, new, IntermezzoKeys.breaksSkipped, .breakSkipped, "breaks", into: &entries)
            counter(old, new, IntermezzoKeys.breaksPostponed, .breakPostponed, "breaks", into: &entries)
        case .bleNearby:
            guard let name = trigger.staticSourceName else { break }
            flip(old, new, BLENearbySource.key(name), "ble", on: .inRange, off: .outOfRange, into: &entries)
        case .fileContent:
            guard let name = trigger.staticSourceName else { break }
            flip(old, new, FileContentSource.key(name), "file", on: .matched, off: .unmatched, into: &entries)
        case .place:
            guard let name = trigger.staticSourceName else { break }
            flip(old, new, PlaceSource.key(name), "place", on: .arrived, off: .left, into: &entries)
        case .resource(let spec):
            let key = Trigger.resourceKey(spec.metric)
            // Wartość spadła poniżej progu = „osiągnięty”; powrót na próg lub powyżej = „próg opuszczony” (odwrotność).
            if let before = int(old[key]), let after = int(new[key]), (before < spec.threshold) != (after < spec.threshold) {
                entries.append(Candidate(after < spec.threshold ? .thresholdReached : .thresholdCleared, "resource", "\(after)"))
            }
        case .folder:
            guard let name = trigger.staticSourceName, let key = Optional(FolderKeys.last(name)),
                  case .string(let before)? = old[key], case .string(let after)? = new[key], before != after,
                  let parsed = FolderKeys.parse(after) else { break }
            entries += folderCandidates(parsed.changes)
        }
        return (exits + entries)
            .filter { trigger.events.contains($0.event) }
            .map { TriggerFire(triggerID: trigger.id, event: $0.event, itemID: $0.itemID, detail: $0.detail, itemLabel: $0.label) }
    }

    /// Najwięcej plików jednego rodzaju zmiany, które odpalają osobno; większa partia (rozpakowane archiwum, synchronizacja) daje
    /// jedno uruchomienie ze wszystkimi ścieżkami w szczegółach (po jednej w wierszu) zamiast tysięcy kolejnych akcji.
    static let maxSeparateFolderFires = 20

    private static func folderCandidates(_ changes: [FolderKeys.Change]) -> [Candidate] {
        let kinds: [(FolderKeys.Change.Kind, TriggerEvent)] = [(.added, .added), (.modified, .modified), (.removed, .removed)]
        var result: [Candidate] = []
        for (kind, event) in kinds {
            let paths = changes.filter { $0.kind == kind }.map(\.path)
            if paths.count > maxSeparateFolderFires {
                result.append(Candidate(event, "batch:\(event.rawValue)", paths.joined(separator: "\n")))
            } else {
                result += paths.map { Candidate(event, $0, $0) }
            }
        }
        return result
    }

    // MARK: - Pomocnicze

    private struct Candidate {
        let event: TriggerEvent, itemID: String, detail: String?, label: String?
        init(_ event: TriggerEvent, _ itemID: String, _ detail: String?, label: String? = nil) {
            self.label = label
            self.event = event
            self.itemID = itemID
            self.detail = detail
        }
    }

    /// Elementy obecne w `new`, a nieobecne w `old` (posortowane). Brak klucza po którejkolwiek
    /// stronie = brak zdarzeń (klucz pojawia się i znika wraz ze startem i stopem źródła).
    private static func added(_ old: StateValue?, _ new: StateValue?) -> [String] {
        guard case .set(let after)? = new, case .set(let before)? = old else { return [] }
        return after.subtracting(before).sorted()
    }

    private static func reminders(_ old: Snapshot, _ new: Snapshot, _ key: StateKey, _ event: TriggerEvent) -> [Candidate] {
        added(old[key], new[key]).compactMap(ReminderElement.decode).map { Candidate(event, $0.key, $0.title, label: $0.list) }
    }

    /// Dodaje kandydatów dla elementów dodanych między `from` a `to`, ograniczonych do `selected`
    /// (klucz elementu → `detail`).
    private static func appeared(
        _ from: Snapshot, _ to: Snapshot, _ key: StateKey, into out: inout [Candidate],
        _ event: TriggerEvent, _ selected: [String: String]
    ) {
        for item in added(from[key], to[key]) {
            if let detail = selected[item] { out.append(Candidate(event, item, detail)) }
        }
    }

    /// Zbiór elementów `id\tnazwa` (monitory, USB, wolumeny, kamery): jedno zdarzenie na element, ograniczone do
    /// wybranych (`wanted` puste = wszystkie). Zmiana samej nazwy elementu o tym samym id to nie nowe podłączenie.
    private static func deviceSet(
        _ old: Snapshot, _ new: Snapshot, _ key: StateKey, _ wanted: Set<String>,
        _ connect: TriggerEvent, _ disconnect: TriggerEvent,
        _ exits: inout [Candidate], _ entries: inout [Candidate]
    ) {
        let started = added(old[key], new[key]).map { split($0, connect) }
        let ended = added(new[key], old[key]).map { split($0, disconnect) }
        let renamed = Set(started.map(\.itemID)).intersection(ended.map(\.itemID))
        // Wpis „~tekst” to dopasowanie po fragmencie nazwy (np. dysk „Backup”), „@kategoria” po kategorii USB,
        // zwykły wpis to dokładny identyfikator. Trzeci człon elementu (kategoria) nie trafia do nazwy w `detail`.
        let namePatterns = wanted.filter { $0.hasPrefix("~") }.map { String($0.dropFirst()) }
        let categories = Set(wanted.filter { $0.hasPrefix("@") }.map { String($0.dropFirst()) })
        let pick = { (c: Candidate) in
            let (name, category) = splitCategory(c.detail)
            return !renamed.contains(c.itemID) && (wanted.isEmpty || wanted.contains(c.itemID)
                || namePatterns.contains { !$0.isEmpty && name.localizedCaseInsensitiveContains($0) }
                || (category.map { $0.split(separator: ",").contains { categories.contains(String($0)) } } ?? false))
        }
        entries += started.filter(pick).map(stripCategory)
        exits += ended.filter(pick).map(stripCategory)
    }

    private static func splitCategory(_ detail: String?) -> (name: String, category: String?) {
        guard let detail else { return ("", nil) }
        guard let tab = detail.lastIndex(of: "\t") else { return (detail, nil) }
        return (String(detail[..<tab]), String(detail[detail.index(after: tab)...]))
    }

    private static func stripCategory(_ c: Candidate) -> Candidate {
        Candidate(c.event, c.itemID, c.detail.map { splitCategory($0).name })
    }

    /// Utwór pasujący do wzorca jako napis „Tytuł — Wykonawca”; `nil`, gdy nic nie gra albo utwór nie pasuje.
    private static func musicLabel(_ spec: MusicSpec, _ encoded: String) -> String? {
        guard let track = MusicTrack.decode(encoded) else { return nil }
        let value: String
        switch spec.field {
        case .title: value = track.title
        case .artist: value = track.artist
        case .album: value = track.album
        case .genre: value = track.genre
        }
        guard matches(spec.pattern, value) else { return nil }
        return track.artist.isEmpty ? track.title : "\(track.title) — \(track.artist)"
    }

    /// Czy kamera lub mikrofon jest w użyciu; `nil`, gdy któregoś z potrzebnych kluczy brakuje (źródło nie działa).
    private static func captureActive(_ capture: CaptureKind, _ state: Snapshot) -> Bool? {
        let camera: Bool? = { if case .set(let s)? = state[SystemStateKeys.camerasRunning] { return !s.isEmpty }; return nil }()
        let microphone: Bool? = { if case .bool(let b)? = state[SystemStateKeys.audioRecording] { return b }; return nil }()
        switch capture {
        case .camera: return camera
        case .microphone: return microphone
        case .either:
            guard let camera, let microphone else { return nil }
            return camera || microphone
        }
    }

    private static func matches(_ spec: AudioOutputSpec, _ output: AudioOutputInfo) -> Bool {
        if !spec.devices.isEmpty { return spec.devices.contains { $0.id == output.uid } }
        return spec.kind == .any || output.transport == spec.kind.rawValue
    }

    /// Licznik, który urósł (obie migawki go mają): jedno odpalenie niezależnie od wielkości skoku.
    private static func counter(
        _ old: Snapshot, _ new: Snapshot, _ key: StateKey, _ event: TriggerEvent, _ item: String,
        into out: inout [Candidate]
    ) {
        if let before = int(old[key]), let after = int(new[key]), after > before {
            out.append(Candidate(event, item, nil))
        }
    }

    /// Stan logiczny, który się odwrócił (obie migawki go mają).
    private static func flip(
        _ old: Snapshot, _ new: Snapshot, _ key: StateKey, _ item: String, on: TriggerEvent, off: TriggerEvent,
        into out: inout [Candidate]
    ) {
        guard case .bool(let before)? = old[key], case .bool(let after)? = new[key], before != after else { return }
        out.append(Candidate(after ? on : off, item, nil))
    }

    private static func split(_ element: String, _ event: TriggerEvent) -> Candidate {
        guard let tab = element.firstIndex(of: "\t") else { return Candidate(event, element, nil) }
        return Candidate(event, String(element[..<tab]), String(element[element.index(after: tab)...]))
    }

    private static func string(_ value: StateValue?) -> String? {
        if case .string(let s)? = value { return s }
        return nil
    }

    private static func int(_ value: StateValue?) -> Int? {
        if case .int(let i)? = value { return i }
        return nil
    }

    private static func power(
        _ threshold: Int?, _ old: Snapshot, _ new: Snapshot,
        _ exits: inout [Candidate], _ entries: inout [Candidate]
    ) {
        if let before = string(old["power.source"]), let after = string(new["power.source"]) {
            if before == "battery", after != "battery" {
                entries.append(Candidate(.acAdapterConnected, "power", after))
            } else if before != "battery", after == "battery" {
                exits.append(Candidate(.acAdapterDisconnected, "power", after))
            }
        }
        if let t = threshold, let before = int(old["power.battery_level"]),
           let after = int(new["power.battery_level"]) {
            if before >= t, after < t { exits.append(Candidate(.batteryBelow, "power", "\(after)%")) }
            if before <= t, after > t { entries.append(Candidate(.batteryAbove, "power", "\(after)%")) }
        }
    }

    /// Tytuł okna, jeśli predykat jest spełniony; w przeciwnym razie `nil`.
    private static func windowMatch(_ app: NamedRef?, _ pattern: TextPattern, _ state: Snapshot) -> String? {
        guard let title = string(state["window.title"]), matches(pattern, title) else { return nil }
        if let app, string(state["app.frontmost.bundle_id"]) != app.id { return nil }
        return title
    }

    private static func matches(_ pattern: TextPattern, _ text: String) -> Bool { pattern.matches(text) }
}
