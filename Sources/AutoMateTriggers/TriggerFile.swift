import AutoMateCore
import Foundation
import AutoMateSources
import Yams

/// Błąd ścisłego parsowania `triggers.yaml`; `path` wskazuje miejsce, np. `triggers[0].vpn`.
public struct TriggerFileError: Error, CustomStringConvertible, Sendable {
    public let path: String
    public let message: String
    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

/// Kodek pliku `triggers.yaml` należącego do GUI: ścisły parser i deterministyczny zapis.
public enum TriggerFile {
    public static let currentVersion = 1

    /// Rodzaje usunięte z programu (HostSwitch zastąpiło eNGF w 0.1.8).
    static let retiredTypes: Set<String> = ["hostSwitch"]

    public static func parse(yaml: String) throws -> [Trigger] {
        if yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let root: Any?
        do { root = try Yams.load(yaml: yaml) } catch {
            throw TriggerFileError(path: "", message: "niepoprawny YAML: \(error)")
        }
        guard let root else { return [] }
        guard let document = root as? [String: Any] else {
            throw TriggerFileError(path: "", message: L("oczekiwano obiektu na najwyższym poziomie"))
        }
        try TriggerParsing.requireKeys(document, allowed: ["version", "triggers"], path: "")
        guard let version = document["version"] as? Int, version == currentVersion else {
            throw TriggerFileError(path: "version", message: "wymagane `version: \(currentVersion)`")
        }
        guard let rawTriggers = document["triggers"] else { return [] }
        guard let list = rawTriggers as? [Any] else {
            throw TriggerFileError(path: "triggers", message: L("oczekiwano listy"))
        }
        var seenNames = Set<String>()
        var seenIDs = Set<UUID>()
        var result: [Trigger] = []
        for (index, raw) in list.enumerated() {
            // Wyzwalacze wycofanego rodzaju są pomijane: bez tego jeden stary wpis zatrzymałby wszystkie pozostałe.
            if let type = (raw as? [String: Any])?["type"] as? String, retiredTypes.contains(type) { continue }
            let trigger = try TriggerParsing.trigger(raw, "triggers[\(index)]")
            if !seenNames.insert(trigger.name).inserted {
                throw TriggerFileError(path: "triggers[\(index)].name", message: L("nazwa '\(trigger.name)' nie jest unikalna"))
            }
            if !seenIDs.insert(trigger.id).inserted {
                throw TriggerFileError(path: "triggers[\(index)].id", message: L("powtórzony identyfikator"))
            }
            result.append(trigger)
        }
        return result
    }

    /// Wyzwalacze są sortowane po `name`, pola zapisywane w stałej kolejności.
    public static func encode(_ triggers: [Trigger]) -> String {
        let sorted = triggers.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        if sorted.isEmpty { return "version: \(currentVersion)\ntriggers: []\n" }
        var out = "version: \(currentVersion)\ntriggers:\n"
        for trigger in sorted { out += TriggerEncoding.trigger(trigger) }
        return out
    }
}

// MARK: - Parsowanie

private enum TriggerParsing {
    static func fail(_ path: String, _ message: String) -> TriggerFileError {
        TriggerFileError(path: path, message: message)
    }

    /// Ścieżka błędu to kontener z nieznanym kluczem (np. `triggers[0].vpn`), nazwa klucza jest w komunikacie.
    static func requireKeys(_ map: [String: Any], allowed: Set<String>, path: String) throws {
        if let unknown = map.keys.filter({ !allowed.contains($0) }).sorted().first {
            throw fail(path, L("nieznany klucz '\(unknown)' (dozwolone: \(allowed.sorted().joined(separator: ", ")))"))
        }
    }

    static func object(_ raw: Any?, _ path: String) throws -> [String: Any] {
        if let map = raw as? [String: Any] { return map }
        // YAML 1.1 czyta niecytowane `on`/`off` jako wartości logiczne, także w kluczach (`actions: { on: … }`).
        guard let loose = raw as? [AnyHashable: Any] else { throw fail(path, L("oczekiwano obiektu")) }
        var out: [String: Any] = [:]
        for (key, value) in loose {
            if let name = key as? String { out[name] = value } else if let flag = key as? Bool { out[flag ? "on" : "off"] = value }
            else { throw fail(path, L("oczekiwano obiektu z kluczami tekstowymi")) }
        }
        return out
    }

    static func string(_ raw: Any?, _ path: String) throws -> String {
        guard let value = raw as? String else { throw fail(path, L("oczekiwano tekstu (wartości specjalne ujmij w cudzysłów)")) }
        return value
    }

    static func optionalString(_ raw: Any?, _ path: String) throws -> String? {
        guard let raw else { return nil }
        return try string(raw, path)
    }

    static func bool(_ raw: Any?, _ path: String, default value: Bool) throws -> Bool {
        guard let raw else { return value }
        guard let flag = raw as? Bool else { throw fail(path, L("oczekiwano true/false")) }
        return flag
    }

    static func list(_ raw: Any?, _ path: String) throws -> [Any] {
        guard let raw else { return [] }
        guard let list = raw as? [Any] else { throw fail(path, L("oczekiwano listy")) }
        return list
    }

    // MARK: Czas

    static func duration(_ raw: Any?, _ path: String, signed: Bool) throws -> Duration {
        guard let raw else { return .zero }
        guard let text = raw as? String else { throw fail(path, L("oczekiwano czasu, np. 30s, 5m, 1h")) }
        var body = Substring(text)
        var negative = false
        if signed, body.hasPrefix("-") {
            negative = true
            body = body.dropFirst()
        }
        guard let parsed = ConfigDuration.parse(String(body)) else {
            throw fail(path, L("zły czas '\(text)' (liczba z jednostką ms|s|m|h\(signed ? ", może być ujemna" : ""))"))
        }
        let (seconds, attoseconds) = parsed.components
        let millis = seconds * 1000 + attoseconds / 1_000_000_000_000_000
        return .milliseconds(negative ? -millis : millis)
    }

    // MARK: Elementy

    static func refs(_ raw: Any?, _ path: String) throws -> [NamedRef] {
        try list(raw, path).enumerated().map { index, item in
            let p = "\(path)[\(index)]"
            return try ref(item, p)
        }
    }

    static func ref(_ raw: Any?, _ path: String) throws -> NamedRef {
        let map = try object(raw, path)
        try requireKeys(map, allowed: ["id", "name"], path: path)
        return NamedRef(id: try string(map["id"], "\(path).id"), name: try string(map["name"], "\(path).name"))
    }

    static func pattern(_ raw: Any?, _ path: String) throws -> TextPattern {
        let map = try object(raw, path)
        try requireKeys(map, allowed: ["mode", "value"], path: path)
        let modeText = try string(map["mode"], "\(path).mode")
        guard let mode = TextPattern.Mode(rawValue: modeText) else {
            let all = TextPattern.Mode.allCases.map(\.rawValue).joined(separator: ", ")
            throw fail("\(path).mode", L("nieznany tryb '\(modeText)' (dozwolone: \(all))"))
        }
        let value = try string(map["value"], "\(path).value")
        if mode == .regex, (try? NSRegularExpression(pattern: value)) == nil {
            throw fail(path, L("niepoprawne wyrażenie regularne '\(value)'"))
        }
        return TextPattern(mode: mode, value: value)
    }

    // MARK: Wyzwalacz

    static let kindNames = [
        "vpn", "calendar", "app", "power", "bluetooth", "window",
        "sleepWake", "screenLock", "session", "lid", "appearance", "monitor", "time",
        "wifi", "lan", "focus", "sun", "usb", "volume", "audio", "camera", "folder", "hotkey",
        "music", "activity", "mouse", "capture", "network", "idle", "displayCount", "audioOutput", "pressure", "resource", "place", "fileContent", "bleNearby", "intermezzo", "engf", "messageReceived", "reminder", "clipboard",
    ]
    /// Rodzaje bez parametrów: sekcja może być pusta albo pominięta.
    static let parameterless: Set<String> = ["power", "sleepWake", "screenLock", "session", "lid", "appearance", "lan", "focus", "activity", "intermezzo", "engf"]

    static func trigger(_ raw: Any, _ path: String) throws -> Trigger {
        let map = try object(raw, path)
        let type = try string(map["type"], "\(path).type")
        guard kindNames.contains(type) else {
            throw fail("\(path).type", L("nieznany typ '\(type)' (dozwolone: \(kindNames.joined(separator: ", ")))"))
        }
        try requireKeys(
            map,
            allowed: ["id", "name", "group", "enabled", "run_when_locked", "cooldown", "type", "events",
                      "include_detail", "actions", type],
            path: path)
        let idText = try string(map["id"], "\(path).id")
        guard let id = UUID(uuidString: idText) else { throw fail("\(path).id", "niepoprawny UUID '\(idText)'") }
        let name = try string(map["name"], "\(path).name")
        if name.trimmingCharacters(in: .whitespaces).isEmpty { throw fail("\(path).name", L("nazwa nie może być pusta")) }

        let parsedKind = try kind(type, map[type], path: "\(path).\(type)")
        let events = try events(map["events"], allowed: parsedKind.allowedEvents, path: "\(path).events")
        if case .power(let threshold) = parsedKind, !events.isDisjoint(with: [.batteryAbove, .batteryBelow]), threshold == nil {
            throw fail("\(path).power.battery_threshold", L("wymagane (1…99) dla zdarzeń batteryAbove/batteryBelow"))
        }
        let (defaultAction, eventActions) = try actions(map["actions"], allowed: parsedKind.allowedEvents, path: "\(path).actions")
        return Trigger(
            id: id, name: name, group: try optionalString(map["group"], "\(path).group"),
            enabled: try bool(map["enabled"], "\(path).enabled", default: true),
            runWhenLocked: try bool(map["run_when_locked"], "\(path).run_when_locked", default: true),
            cooldown: try duration(map["cooldown"], "\(path).cooldown", signed: false),
            kind: parsedKind, events: events,
            includeDetail: try bool(map["include_detail"], "\(path).include_detail", default: false),
            defaultAction: defaultAction, eventActions: eventActions)
    }

    static func kind(_ type: String, _ raw: Any?, path: String) throws -> TriggerKind {
        // Sekcja rodzajów bez parametrów (i `power` bez progu) może być pominięta; pozostałe rodzaje ją wymagają.
        if raw == nil, !parameterless.contains(type) { throw fail(path, L("brak sekcji '\(type)'")) }
        let map = raw == nil ? [:] : try object(raw, path)
        switch type {
        case "vpn":
            try requireKeys(map, allowed: ["services"], path: path)
            return .vpn(services: try refs(map["services"], "\(path).services"))
        case "calendar":
            try requireKeys(
                map, allowed: ["calendars", "title", "start_offset", "end_offset", "include_all_day"], path: path)
            return .calendar(CalendarTriggerSpec(
                calendars: try refs(map["calendars"], "\(path).calendars"),
                title: try map["title"].map { try pattern($0, "\(path).title") },
                startOffset: try duration(map["start_offset"], "\(path).start_offset", signed: true),
                endOffset: try duration(map["end_offset"], "\(path).end_offset", signed: true),
                includeAllDay: try bool(map["include_all_day"], "\(path).include_all_day", default: false)))
        case "app":
            try requireKeys(map, allowed: ["apps", "delay"], path: path)
            return .app(
                apps: try refs(map["apps"], "\(path).apps"),
                delay: try duration(map["delay"], "\(path).delay", signed: false))
        case "power":
            try requireKeys(map, allowed: ["battery_threshold"], path: path)
            var threshold: Int?
            if let rawThreshold = map["battery_threshold"] {
                guard let value = rawThreshold as? Int, (1...99).contains(value) else {
                    throw fail("\(path).battery_threshold", L("oczekiwano liczby całkowitej 1…99"))
                }
                threshold = value
            }
            return .power(batteryThreshold: threshold)
        case "bluetooth":
            try requireKeys(map, allowed: ["devices"], path: path)
            return .bluetooth(devices: try refs(map["devices"], "\(path).devices"))
        case "sleepWake", "screenLock", "session", "lid", "appearance", "lan", "focus", "activity", "intermezzo", "engf":
            try requireKeys(map, allowed: [], path: path)
            return switch type {
            case "sleepWake": .sleepWake
            case "screenLock": .screenLock
            case "session": .session
            case "lid": .lid
            case "lan": .lan
            case "focus": .focus
            case "activity": .activity
            case "intermezzo": .intermezzo
            case "engf": .engf
            default: .appearance
            }
        case "wifi":
            try requireKeys(map, allowed: ["networks"], path: path)
            return .wifi(networks: try refs(map["networks"], "\(path).networks"))
        case "usb":
            try requireKeys(map, allowed: ["devices"], path: path)
            return .usb(devices: try refs(map["devices"], "\(path).devices"))
        case "messageReceived":
            try requireKeys(map, allowed: ["senders", "any_sender", "text"], path: path)
            let senders = map["senders"] == nil ? [] : try refs(map["senders"], "\(path).senders")
            let anySender = try bool(map["any_sender"], "\(path).any_sender", default: false)
            if senders.isEmpty, !anySender { throw fail(path, L("wskaż nadawców (senders) albo ustaw any_sender: true")) }
            let text = try map["text"].map { try pattern($0, "\(path).text") }
            if let text, text.value.isEmpty { throw fail("\(path).text.value", L("wzorzec nie może być pusty")) }
            return .messageReceived(MessageSpec(senders: senders, anySender: anySender, text: text))
        case "reminder":
            try requireKeys(map, allowed: ["lists", "all_day_time"], path: path)
            return .reminder(ReminderSpec(
                lists: map["lists"] == nil ? [] : try refs(map["lists"], "\(path).lists"),
                dayMinutes: map["all_day_time"] == nil
                    ? ReminderSpec.defaultDayMinutes : try clock(map["all_day_time"], "\(path).all_day_time")))
        case "clipboard":
            try requireKeys(map, allowed: ["ignored_apps", "include_text"], path: path)
            return .clipboard(ClipboardSpec(
                ignoredApps: map["ignored_apps"] == nil ? [] : try refs(map["ignored_apps"], "\(path).ignored_apps"),
                includeText: try bool(map["include_text"], "\(path).include_text", default: false)))
        case "volume":
            try requireKeys(map, allowed: ["volumes"], path: path)
            return .volume(volumes: try refs(map["volumes"], "\(path).volumes"))
        case "camera":
            try requireKeys(map, allowed: ["cameras"], path: path)
            return .camera(cameras: try refs(map["cameras"], "\(path).cameras"))
        case "audio":
            try requireKeys(map, allowed: ["min_playing"], path: path)
            return .audio(minPlaying: try duration(map["min_playing"], "\(path).min_playing", signed: false))
        case "folder":
            try requireKeys(map, allowed: ["path"], path: path)
            let folder = try string(map["path"], "\(path).path")
            if !folder.hasPrefix("/") { throw fail("\(path).path", L("oczekiwano ścieżki bezwzględnej")) }
            return .folder(path: folder)
        case "sun":
            try requireKeys(map, allowed: ["event", "offset"], path: path)
            let eventText = try string(map["event"], "\(path).event")
            guard let event = SunEvent(rawValue: eventText) else {
                throw fail("\(path).event", L("nieznane zdarzenie '\(eventText)' (dozwolone: sunrise, sunset)"))
            }
            let seconds = try duration(map["offset"], "\(path).offset", signed: true).components.seconds
            let minutes = Int((Double(seconds) / 60).rounded())
            if abs(minutes) > 720 { throw fail("\(path).offset", L("przesunięcie do 12 godzin")) }
            return .sun(SunSpec(event: event, offsetMinutes: minutes))
        case "music":
            try requireKeys(map, allowed: ["field", "pattern"], path: path)
            let fieldText = try string(map["field"], "\(path).field")
            guard let field = MusicField(rawValue: fieldText) else {
                throw fail("\(path).field", L("nieznane pole '\(fieldText)' (dozwolone: \(MusicField.allCases.map(\.rawValue).joined(separator: ", ")))"))
            }
            let pattern = try pattern(map["pattern"], "\(path).pattern")
            if pattern.value.isEmpty { throw fail("\(path).pattern", L("wzorzec nie może być pusty")) }
            return .music(MusicSpec(field: field, pattern: pattern))
        case "mouse":
            try requireKeys(map, allowed: ["button", "modifiers"], path: path)
            let match = MouseMatch(
                button: try integer(map["button"], "\(path).button", default: 0),
                modifiers: try integer(map["modifiers"], "\(path).modifiers", default: 0))
            if !(0...15).contains(match.button) { throw fail("\(path).button", L("oczekiwano numeru przycisku 0…15")) }
            if !(0...15).contains(match.modifiers) { throw fail("\(path).modifiers", L("oczekiwano maski 0…15")) }
            return .mouse(match)
        case "capture":
            try requireKeys(map, allowed: ["kind"], path: path)
            return .capture(try enumValue(map["kind"], "\(path).kind", CaptureKind.self))
        case "network":
            try requireKeys(map, allowed: ["interface"], path: path)
            return .network(try enumValue(map["interface"], "\(path).interface", NetworkInterfaceKind.self))
        case "idle":
            try requireKeys(map, allowed: ["threshold"], path: path)
            let threshold = try duration(map["threshold"], "\(path).threshold", signed: false)
            if threshold < .seconds(10) || threshold > .seconds(86_400) { throw fail("\(path).threshold", L("oczekiwano czasu od 10s do 24h")) }
            return .idle(threshold: threshold)
        case "displayCount":
            try requireKeys(map, allowed: ["minimum"], path: path)
            let minimum = try integer(map["minimum"], "\(path).minimum", default: 1)
            if !(1...16).contains(minimum) { throw fail("\(path).minimum", L("oczekiwano liczby 1…16")) }
            return .displayCount(minimum: minimum)
        case "audioOutput":
            try requireKeys(map, allowed: ["kind", "devices"], path: path)
            let kind = map["kind"] == nil ? AudioOutputKind.any : try enumValue(map["kind"], "\(path).kind", AudioOutputKind.self)
            return .audioOutput(AudioOutputSpec(kind: kind, devices: try refs(map["devices"], "\(path).devices")))
        case "pressure":
            try requireKeys(map, allowed: ["metric", "level"], path: path)
            let metric = try enumValue(map["metric"], "\(path).metric", PressureMetric.self)
            let level = try integer(map["level"], "\(path).level", default: 0)
            if !PressureSpec.levels(metric).contains(level) {
                throw fail("\(path).level", L("oczekiwano poziomu \(PressureSpec.levels(metric).lowerBound)…\(PressureSpec.levels(metric).upperBound)"))
            }
            return .pressure(PressureSpec(metric: metric, level: level))
        case "bleNearby":
            try requireKeys(map, allowed: ["name", "min_rssi", "absent_after"], path: path)
            let match = BLENearbyMatch(
                namePart: try string(map["name"], "\(path).name"),
                minRSSI: try integer(map["min_rssi"], "\(path).min_rssi", default: -75),
                absentSeconds: map["absent_after"] == nil
                    ? 60 : Int(try duration(map["absent_after"], "\(path).absent_after", signed: false).components.seconds))
            if let problem = match.problem { throw fail(path, problem) }
            return .bleNearby(match)
        case "fileContent":
            try requireKeys(map, allowed: ["path", "pattern"], path: path)
            let file = try string(map["path"], "\(path).path")
            if !file.hasPrefix("/") { throw fail("\(path).path", L("oczekiwano ścieżki bezwzględnej")) }
            let pattern = try pattern(map["pattern"], "\(path).pattern")
            if pattern.value.isEmpty { throw fail("\(path).pattern.value", L("wzorzec nie może być pusty")) }
            return .fileContent(path: file, pattern: pattern)
        case "place":
            try requireKeys(map, allowed: ["latitude", "longitude", "radius"], path: path)
            let region = PlaceRegion(
                latitude: try number(map["latitude"], "\(path).latitude"),
                longitude: try number(map["longitude"], "\(path).longitude"),
                radius: try integer(map["radius"], "\(path).radius", default: 0))
            if let problem = region.problem { throw fail(path, problem) }
            return .place(region)
        case "resource":
            try requireKeys(map, allowed: ["metric", "threshold"], path: path)
            let metric = try enumValue(map["metric"], "\(path).metric", ResourceMetric.self)
            let threshold = try integer(map["threshold"], "\(path).threshold", default: 0)
            if !ResourceSpec.limits(metric).contains(threshold) {
                throw fail("\(path).threshold", L("oczekiwano progu \(ResourceSpec.limits(metric).lowerBound)…\(ResourceSpec.limits(metric).upperBound)"))
            }
            return .resource(ResourceSpec(metric: metric, threshold: threshold))
        case "hotkey":
            try requireKeys(map, allowed: ["key_code", "modifiers", "label"], path: path)
            let key = HotKey(
                keyCode: try integer(map["key_code"], "\(path).key_code", default: -1),
                modifiers: try integer(map["modifiers"], "\(path).modifiers", default: 0),
                label: try string(map["label"], "\(path).label"))
            if !(0...127).contains(key.keyCode) { throw fail("\(path).key_code", L("oczekiwano kodu klawisza 0…127")) }
            if key.modifiers & (HotKey.command | HotKey.control | HotKey.option) == 0 {
                throw fail("\(path).modifiers", L("skrót musi zawierać ⌘, ⌃ albo ⌥ (maska: ⌘ 1, ⇧ 2, ⌥ 4, ⌃ 8)"))
            }
            return .hotkey(key)
        case "monitor":
            try requireKeys(map, allowed: ["displays"], path: path)
            return .monitor(displays: try refs(map["displays"], "\(path).displays"))
        case "time":
            return .time(try schedule(map, path))
        default:  // window
            try requireKeys(map, allowed: ["app", "title"], path: path)
            let title = try pattern(map["title"], "\(path).title")
            if title.value.isEmpty { throw fail("\(path).title", L("wzorzec tytułu okna nie może być pusty")) }
            return .window(app: try map["app"].map { try ref($0, "\(path).app") }, title: title)
        }
    }

    // MARK: Czas

    static func schedule(_ map: [String: Any], _ path: String) throws -> TimeSchedule {
        try requireKeys(
            map, allowed: ["unit", "every", "hour", "minute", "weekdays", "between", "catch_up"], path: path)
        let unitText = try string(map["unit"], "\(path).unit")
        guard let unit = TimeSchedule.Unit(rawValue: unitText) else {
            let all = TimeSchedule.Unit.allCases.map(\.rawValue).joined(separator: ", ")
            throw fail("\(path).unit", L("nieznana jednostka '\(unitText)' (dozwolone: \(all))"))
        }
        var weekdays = TimeSchedule.allWeekdays
        if let rawDays = map["weekdays"] {
            guard let list = rawDays as? [Any] else { throw fail("\(path).weekdays", L("oczekiwano listy liczb 1…7")) }
            weekdays = Set(try list.map { item in
                guard let day = item as? Int, (1...7).contains(day) else {
                    throw fail("\(path).weekdays", L("dzień tygodnia to liczba 1…7 (1 = poniedziałek)"))
                }
                return day
            })
        }
        var between: TimeSchedule.Window?
        if let rawBetween = map["between"] {
            let m = try object(rawBetween, "\(path).between")
            try requireKeys(m, allowed: ["from", "to"], path: "\(path).between")
            between = TimeSchedule.Window(
                fromMinutes: try clock(m["from"], "\(path).between.from"), toMinutes: try clock(m["to"], "\(path).between.to"))
        }
        let schedule = TimeSchedule(
            unit: unit, every: try integer(map["every"], "\(path).every", default: 1),
            hour: try integer(map["hour"], "\(path).hour", default: 0),
            minute: try integer(map["minute"], "\(path).minute", default: 0),
            weekdays: weekdays, between: between,
            catchUp: try bool(map["catch_up"], "\(path).catch_up", default: false))
        if let problem = schedule.problem { throw fail(path, problem) }
        return schedule
    }

    static func enumValue<E: RawRepresentable & CaseIterable>(_ raw: Any?, _ path: String, _ type: E.Type) throws -> E
    where E.RawValue == String {
        let text = try string(raw, path)
        guard let value = E(rawValue: text) else {
            throw fail(path, L("nieznana wartość '\(text)' (dozwolone: \(E.allCases.map(\.rawValue).joined(separator: ", ")))"))
        }
        return value
    }

    static func integer(_ raw: Any?, _ path: String, default value: Int) throws -> Int {
        guard let raw else { return value }
        guard let number = raw as? Int else { throw fail(path, L("oczekiwano liczby całkowitej")) }
        return number
    }

    /// Liczba rzeczywista; liczba całkowita w pliku (`52`) też jest poprawna.
    static func number(_ raw: Any?, _ path: String) throws -> Double {
        if let double = raw as? Double { return double }
        if let int = raw as? Int { return Double(int) }
        throw fail(path, L("oczekiwano liczby"))
    }

    /// „HH:MM” w cudzysłowie (niecytowane `12:30` YAML 1.1 czyta jako liczbę sześćdziesiętną).
    static func clock(_ raw: Any?, _ path: String) throws -> Int {
        let text = try string(raw, path)
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else {
            throw fail(path, L("oczekiwano godziny w postaci \"HH:MM\""))
        }
        return h * 60 + m
    }

    static func events(_ raw: Any?, allowed: Set<TriggerEvent>, path: String) throws -> Set<TriggerEvent> {
        guard raw != nil else { throw fail(path, L("brak listy zdarzeń")) }
        var result = Set<TriggerEvent>()
        for item in try list(raw, path) {
            // Ręcznie pisane `events: [on, off]`: YAML 1.1 zamienia je na wartości logiczne.
            let text: String
            if let flag = item as? Bool { text = flag ? "on" : "off" } else { text = try string(item, path) }
            guard let event = TriggerEvent(rawValue: text), allowed.contains(event) else {
                let names = TriggerEvent.allCases.filter(allowed.contains).map(\.rawValue).joined(separator: ", ")
                throw fail(path, L("zdarzenie '\(text)' niedozwolone dla tego typu (dozwolone: \(names))"))
            }
            result.insert(event)
        }
        if result.isEmpty { throw fail(path, L("lista zdarzeń nie może być pusta")) }
        return result
    }

    static func actions(
        _ raw: Any?, allowed: Set<TriggerEvent>, path: String
    ) throws -> (TriggerAction?, [TriggerEvent: TriggerAction]) {
        guard let raw else { return (nil, [:]) }
        let map = try object(raw, path)
        var defaultAction: TriggerAction?
        var byEvent: [TriggerEvent: TriggerAction] = [:]
        for key in map.keys.sorted() {
            let actionPath = "\(path).\(key)"
            if key == "default" {
                defaultAction = try action(map[key], actionPath)
            } else if let event = TriggerEvent(rawValue: key), allowed.contains(event) {
                byEvent[event] = try action(map[key], actionPath)
            } else {
                throw fail(path, L("klucz '\(key)' to nie `default` ani zdarzenie dozwolone dla tego typu"))
            }
        }
        return (defaultAction, byEvent)
    }

    static func action(_ raw: Any?, _ path: String) throws -> TriggerAction {
        let map = try object(raw, path)
        try requireKeys(map, allowed: ["shortcut", "notify", "intermezzo", "engf", "speak"], path: path)
        var shortcut: ShortcutRef?
        if let rawShortcut = map["shortcut"] {
            let m = try object(rawShortcut, "\(path).shortcut")
            try requireKeys(m, allowed: ["name", "id"], path: "\(path).shortcut")
            let name = try string(m["name"], "\(path).shortcut.name")
            if name.isEmpty || name.hasPrefix("-") { throw fail("\(path).shortcut.name", L("niepoprawna nazwa skrótu")) }
            shortcut = ShortcutRef(name: name, id: try optionalString(m["id"], "\(path).shortcut.id"))
        }
        var notify: NotifyTemplate?
        if let rawNotify = map["notify"] {
            let m = try object(rawNotify, "\(path).notify")
            try requireKeys(m, allowed: ["title", "body"], path: "\(path).notify")
            notify = NotifyTemplate(
                title: try string(m["title"], "\(path).notify.title"), body: try string(m["body"], "\(path).notify.body"))
        }
        var intermezzo: String?
        if let rawCommand = map["intermezzo"] {
            let command = try string(rawCommand, "\(path).intermezzo")
            guard let normalized = IntermezzoCommand.normalize(command) else {
                throw fail("\(path).intermezzo", L("nieznane polecenie Intermezzo '\(command)'"))
            }
            intermezzo = normalized
        }
        var engf: String?
        if let rawCommand = map["engf"] {
            let command = try string(rawCommand, "\(path).engf")
            guard let normalized = EngfCommand.normalize(command) else {
                throw fail("\(path).engf", L("nieznane polecenie eNGF '\(command)'"))
            }
            engf = normalized
        }
        var speak: SpeakTemplate?
        if let rawSpeak = map["speak"] {
            let m = try object(rawSpeak, "\(path).speak")
            try requireKeys(m, allowed: ["text", "voice", "device"], path: "\(path).speak")
            let text = try string(m["text"], "\(path).speak.text")
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw fail("\(path).speak.text", L("tekst do przeczytania nie może być pusty")) }
            let voice = try optionalString(m["voice"], "\(path).speak.voice")
            if let voice, voice.hasPrefix("-") { throw fail("\(path).speak.voice", L("niepoprawna nazwa głosu")) }
            speak = SpeakTemplate(text: text, voice: voice, device: try m["device"].map { try ref($0, "\(path).speak.device") })
        }
        let action = TriggerAction(shortcut: shortcut, notify: notify, intermezzo: intermezzo, engf: engf, speak: speak)
        if action.isEmpty { throw fail(path, L("akcja musi zawierać `shortcut`, `notify`, `intermezzo`, `engf` lub `speak`")) }
        return action
    }
}

// MARK: - Zapis

private enum TriggerEncoding {
    /// Tekst zawsze w cudzysłowie (styl podwójny YAML = ucieczki jak w JSON), więc `on`, `12:30`, `-` są bezpieczne.
    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let s where needsEscape(s.value):
                out += String(format: "\\u%04X", s.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// Znaki sterujące (C0, C1, DEL), niewidoczne końce linii, BOM i nieznaki: bez ucieczki Yams odrzuca plik.
    private static func needsEscape(_ value: UInt32) -> Bool {
        value < 0x20 || (0x7F...0x9F).contains(value) || value == 0x2028 || value == 0x2029
            || value == 0xFEFF || value == 0xFFFE || value == 0xFFFF
    }

    static func duration(_ value: Duration) -> String {
        let (seconds, attoseconds) = value.components
        let millis = seconds * 1000 + attoseconds / 1_000_000_000_000_000
        if millis == 0 { return "0s" }
        let magnitude = abs(millis)
        let sign = millis < 0 ? "-" : ""
        if magnitude % 3_600_000 == 0 { return "\(sign)\(magnitude / 3_600_000)h" }
        if magnitude % 60_000 == 0 { return "\(sign)\(magnitude / 60_000)m" }
        if magnitude % 1000 == 0 { return "\(sign)\(magnitude / 1000)s" }
        return "\(sign)\(magnitude)ms"
    }

    /// Słowa, które YAML 1.1 czyta jako wartości logiczne, muszą być w cudzysłowie (`on`, `off`); reszta zostaje jak była,
    /// więc zapis istniejących plików się nie zmienia.
    static func yamlWord(_ word: String) -> String { ["on", "off"].contains(word) ? "\"\(word)\"" : word }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    static func ref(_ r: NamedRef) -> String { "{id: \(quote(r.id)), name: \(quote(r.name))}" }

    static func pattern(_ p: TextPattern) -> String { "{mode: \(p.mode.rawValue), value: \(quote(p.value))}" }

    static func refList(_ key: String, _ refs: [NamedRef], indent: String) -> String {
        if refs.isEmpty { return "\(indent)\(key): []\n" }
        return "\(indent)\(key):\n" + refs.map { "\(indent)  - \(ref($0))\n" }.joined()
    }

    static func trigger(_ t: Trigger) -> String {
        var out = "  - id: \(t.id.uuidString)\n"
        out += "    name: \(quote(t.name))\n"
        if let group = t.group { out += "    group: \(quote(group))\n" }
        out += "    enabled: \(t.enabled)\n    run_when_locked: \(t.runWhenLocked)\n"
        out += "    cooldown: \(duration(t.cooldown))\n    type: \(t.kind.typeName)\n"
        out += kind(t.kind)
        let events = TriggerEvent.allCases.filter(t.events.contains).map { yamlWord($0.rawValue) }.joined(separator: ", ")
        out += "    events: [\(events)]\n    include_detail: \(t.includeDetail)\n"
        out += actions(t)
        return out
    }

    static func kind(_ kind: TriggerKind) -> String {
        let i = "      "
        var out = "    \(kind.typeName):"
        switch kind {
        case .vpn(let services):
            out += "\n" + refList("services", services, indent: i)
        case .calendar(let spec):
            out += "\n" + refList("calendars", spec.calendars, indent: i)
            if let title = spec.title { out += "\(i)title: \(pattern(title))\n" }
            out += "\(i)start_offset: \(duration(spec.startOffset))\n\(i)end_offset: \(duration(spec.endOffset))\n"
            out += "\(i)include_all_day: \(spec.includeAllDay)\n"
        case .app(let apps, let delay):
            out += "\n" + refList("apps", apps, indent: i) + "\(i)delay: \(duration(delay))\n"
        case .power(let threshold):
            out += threshold.map { "\n\(i)battery_threshold: \($0)\n" } ?? " {}\n"
        case .bluetooth(let devices):
            out += "\n" + refList("devices", devices, indent: i)
        case .window(let app, let title):
            out += "\n"
            if let app { out += "\(i)app: \(ref(app))\n" }
            out += "\(i)title: \(pattern(title))\n"
        case .sleepWake, .screenLock, .session, .lid, .appearance:
            out += " {}\n"
        case .lan, .focus, .activity, .intermezzo, .engf:
            out += " {}\n"
        case .wifi(let networks):
            out += "\n" + refList("networks", networks, indent: i)
        case .usb(let devices):
            out += "\n" + refList("devices", devices, indent: i)
        case .messageReceived(let spec):
            out += "\n"
            if !spec.senders.isEmpty { out += refList("senders", spec.senders, indent: i) }
            if spec.anySender { out += "\(i)any_sender: true\n" }
            if let text = spec.text { out += "\(i)text: \(pattern(text))\n" }
        case .reminder(let spec):
            out += "\n" + refList("lists", spec.lists, indent: i) + "\(i)all_day_time: \"\(clock(spec.dayMinutes))\"\n"
        case .clipboard(let spec):
            out += "\n" + refList("ignored_apps", spec.ignoredApps, indent: i) + "\(i)include_text: \(spec.includeText)\n"
        case .volume(let volumes):
            out += "\n" + refList("volumes", volumes, indent: i)
        case .camera(let cameras):
            out += "\n" + refList("cameras", cameras, indent: i)
        case .audio(let minPlaying):
            out += "\n\(i)min_playing: \(duration(minPlaying))\n"
        case .folder(let path):
            out += "\n\(i)path: \(quote(path))\n"
        case .sun(let spec):
            out += "\n\(i)event: \(spec.event.rawValue)\n\(i)offset: \(duration(.seconds(spec.offsetMinutes * 60)))\n"
        case .hotkey(let key):
            out += "\n\(i)key_code: \(key.keyCode)\n\(i)modifiers: \(key.modifiers)\n\(i)label: \(quote(key.label))\n"
        case .music(let spec):
            out += "\n\(i)field: \(spec.field.rawValue)\n\(i)pattern: \(pattern(spec.pattern))\n"
        case .mouse(let match):
            out += "\n\(i)button: \(match.button)\n\(i)modifiers: \(match.modifiers)\n"
        case .capture(let capture):
            out += "\n\(i)kind: \(capture.rawValue)\n"
        case .network(let interface):
            out += "\n\(i)interface: \(interface.rawValue)\n"
        case .idle(let threshold):
            out += "\n\(i)threshold: \(duration(threshold))\n"
        case .displayCount(let minimum):
            out += "\n\(i)minimum: \(minimum)\n"
        case .audioOutput(let spec):
            out += "\n\(i)kind: \(spec.kind.rawValue)\n" + refList("devices", spec.devices, indent: i)
        case .pressure(let spec):
            out += "\n\(i)metric: \(spec.metric.rawValue)\n\(i)level: \(spec.level)\n"
        case .bleNearby(let match):
            out += "\n\(i)name: \(quote(match.namePart))\n\(i)min_rssi: \(match.minRSSI)\n\(i)absent_after: \(duration(.seconds(match.absentSeconds)))\n"
        case .fileContent(let file, let pattern):
            out += "\n\(i)path: \(quote(file))\n\(i)pattern: \(Self.pattern(pattern))\n"
        case .place(let region):
            out += "\n\(i)latitude: \(region.latitude)\n\(i)longitude: \(region.longitude)\n\(i)radius: \(region.radius)\n"
        case .resource(let spec):
            out += "\n\(i)metric: \(spec.metric.rawValue)\n\(i)threshold: \(spec.threshold)\n"
        case .monitor(let displays):
            out += "\n" + refList("displays", displays, indent: i)
        case .time(let s):
            out += "\n\(i)unit: \(s.unit.rawValue)\n\(i)every: \(s.every)\n\(i)hour: \(s.hour)\n\(i)minute: \(s.minute)\n"
            out += "\(i)weekdays: [\(s.weekdays.sorted().map(String.init).joined(separator: ", "))]\n"
            if let b = s.between { out += "\(i)between: {from: \"\(clock(b.fromMinutes))\", to: \"\(clock(b.toMinutes))\"}\n" }
            out += "\(i)catch_up: \(s.catchUp)\n"
        }
        return out
    }

    static func action(_ key: String, _ a: TriggerAction) -> String {
        var out = "      \(key):\n"
        if let s = a.shortcut {
            out += "        shortcut: {name: \(quote(s.name))" + (s.id.map { ", id: \(quote($0))" } ?? "") + "}\n"
        }
        if let c = a.intermezzo { out += "        intermezzo: \(quote(c))\n" }
        if let c = a.engf { out += "        engf: \(quote(c))\n" }
        if let n = a.notify { out += "        notify: {title: \(quote(n.title)), body: \(quote(n.body))}\n" }
        if let s = a.speak {
            out += "        speak: {text: \(quote(s.text))" + (s.voice.map { ", voice: \(quote($0))" } ?? "")
                + (s.device.map { ", device: \(ref($0))" } ?? "") + "}\n"
        }
        return out
    }

    static func actions(_ t: Trigger) -> String {
        var body = ""
        if let d = t.defaultAction { body += action("default", d) }
        for event in TriggerEvent.allCases {
            if let a = t.eventActions[event] { body += action(yamlWord(event.rawValue), a) }
        }
        return body.isEmpty ? "" : "    actions:\n" + body
    }
}
