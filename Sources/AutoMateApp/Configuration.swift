import Foundation
import AutoMateCore
import AutoMateRules
import AutoMateSources
import Yams

/// Cała konfiguracja demona z jednego pliku YAML: sekcja `calendar` (filtr i nazwane dopasowania)
/// oraz `rules`. Ładowanie jest ścisłe: nieznane klucze, zły regex/czas i reguły odwołujące się do
/// nieistniejących kluczy kończą się `RuleParseError` ze ścieżką — nic nie jest po cichu pomijane.
public struct Configuration: Sendable {
    public let calendarFilter: CalendarFilter
    public let matchers: [CalendarMatcher]
    public let rules: [Rule]

    /// Konfiguracja bez reguł i dopasowań (np. gdy plik jest zepsuty przy starcie).
    public static let empty = Configuration(calendarFilter: .default, matchers: [], rules: [])

    /// Klucze, których żądają wszystkie reguły (podstawa `retain`).
    public var demandedKeys: Set<StateKey> {
        rules.reduce(into: Set<StateKey>()) { $0.formUnion($1.keys) }
    }

    public static func parse(yaml: String) throws -> Configuration {
        let root: Any?
        do { root = try Yams.load(yaml: yaml) } catch {
            throw RuleParseError(path: "", message: "niepoprawny YAML: \(error)")
        }
        guard let document = root as? [String: Any] else {
            throw RuleParseError(path: "", message: L("oczekiwano obiektu na najwyższym poziomie"))
        }
        try ConfigurationParser.requireKeys(document, allowed: ["calendar", "rules"], path: "")

        let (filter, matchers) = try ConfigurationParser.parseCalendar(document["calendar"])
        let rules = try RuleParser.parse(yaml: yaml)
        let known = knownKeys(matchers: matchers)
        for (index, rule) in rules.enumerated() {
            if let unknown = rule.keys.filter({ !isKnown($0, known) }).sorted().first {
                throw RuleParseError(
                    path: "rules[\(index)].when",
                    message: L("nieznany klucz '\(String(describing: unknown))' (literówka albo dopasowanie/źródło nie jest skonfigurowane)"))
            }
        }
        return Configuration(calendarFilter: filter, matchers: matchers, rules: rules)
    }

    // MARK: - Znane klucze

    /// Klucze o stałych nazwach ze źródeł rejestrowanych przez `Daemon.production` (wcześniej tylko pierwsze sześć źródeł, więc
    /// np. `screen.locked` dawało błąd konfiguracji, choć demon go dostarcza). Klucze z nazwą nadaną w wyzwalaczu (folder, skrót
    /// klawiszowy, mysz, bezczynność, miejsce, treść pliku, Bluetooth w zasięgu, czas i słońce) zostają sprawą `triggers.yaml`.
    static func knownKeys(matchers: [CalendarMatcher]) -> Set<StateKey> {
        VPNSource.knownKeys.union(PowerSource.knownKeys).union(AppSource.knownKeys).union(BluetoothSource.knownKeys).union(WindowSource.knownKeys)
            .union(CalendarEvaluator.allKeys(matchers: matchers)).union(SystemStateKeys.all).union(EngfKeys.all).union(IntermezzoKeys.all)
            .union([MessagesSource.countKey, MessagesSource.lastKey, ClipboardSource.countKey, ClipboardSource.lastKey, SystemResourceProvider.memoryKey, SystemResourceProvider.diskKey])
    }

    /// Identyfikatory źródeł rejestrowanych przez `Daemon.production` (do kluczy `source.<id>.status`).
    static let sourceIDs: Set<String> = [
        "vpn", "calendar", "power", "app", "bluetooth", "window", "screen", "appearance", "lid", "monitor", "sleep", "session",
        "wifi", "lan", "focus", "usb", "volume", "camera", "audio", "music", "activity", "net", "system", "resource", "intermezzo", "engf",
        "messages", "clipboard",
    ]

    /// Klucze źródeł z listy lub status zarejestrowanego źródła (`source.<id>.status`).
    private static func isKnown(_ key: StateKey, _ known: Set<StateKey>) -> Bool {
        if known.contains(key) { return true }
        return sourceIDs.contains { StateKey.sourceStatus($0) == key }
    }
}

enum ConfigurationParser {
    static func requireKeys(_ map: [String: Any], allowed: Set<String>, path: String) throws {
        if let unknown = map.keys.filter({ !allowed.contains($0) }).sorted().first {
            throw RuleParseError(
                path: path.isEmpty ? unknown : "\(path).\(unknown)",
                message: L("nieznany klucz '\(unknown)' (dozwolone: \(allowed.sorted().joined(separator: ", ")))"))
        }
    }

    static func parseCalendar(_ raw: Any?) throws -> (CalendarFilter, [CalendarMatcher]) {
        guard let raw else { return (.default, []) }
        guard let map = raw as? [String: Any] else {
            throw RuleParseError(path: "calendar", message: L("oczekiwano obiektu"))
        }
        try requireKeys(map, allowed: ["filter", "matchers"], path: "calendar")
        let filter = try parseFilter(map["filter"])
        let matchers = try parseMatchers(map["matchers"])
        return (filter, matchers)
    }

    // MARK: - Filtr

    private static func parseFilter(_ raw: Any?) throws -> CalendarFilter {
        var filter = CalendarFilter.default
        guard let raw else { return filter }
        guard let map = raw as? [String: Any] else {
            throw RuleParseError(path: "calendar.filter", message: L("oczekiwano obiektu"))
        }
        let path = "calendar.filter"
        try requireKeys(
            map, allowed: ["include_all_day", "include_declined", "include_cancelled", "include_free", "calendars"],
            path: path)
        if let v = try bool(map["include_all_day"], "\(path).include_all_day") { filter.excludeAllDay = !v }
        if let v = try bool(map["include_declined"], "\(path).include_declined") { filter.excludeDeclined = !v }
        if let v = try bool(map["include_cancelled"], "\(path).include_cancelled") { filter.excludeCancelled = !v }
        if let v = try bool(map["include_free"], "\(path).include_free") { filter.excludeFree = !v }
        filter.calendars = try stringSet(map["calendars"], "\(path).calendars")
        return filter
    }

    // MARK: - Dopasowania

    /// Dopasowania `t-<id>` kompiluje z wyzwalaczy `Trigger.calendarMatcher`; ręczne by z nimi kolidowały.
    private static let reservedMatcherPrefix = "t-"

    private static let matcherName = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]+$")

    private static func parseMatchers(_ raw: Any?) throws -> [CalendarMatcher] {
        guard let raw else { return [] }
        guard let map = raw as? [String: Any] else {
            throw RuleParseError(path: "calendar.matchers", message: L("oczekiwano obiektu nazwa → kryteria"))
        }
        return try map.keys.sorted().map { name in
            let path = "calendar.matchers.\(name)"
            let range = NSRange(name.startIndex..., in: name)
            guard matcherName.firstMatch(in: name, range: range) != nil else {
                throw RuleParseError(path: path, message: L("nazwa dopasowania może zawierać tylko litery, cyfry, _ i -"))
            }
            guard !name.hasPrefix(reservedMatcherPrefix) else {
                throw RuleParseError(
                    path: path, message: L("przedrostek '\(reservedMatcherPrefix)' jest zarezerwowany dla wyzwalaczy z GUI"))
            }
            guard let body = map[name] as? [String: Any] else {
                throw RuleParseError(path: path, message: L("oczekiwano obiektu z kryteriami"))
            }
            return try parseMatcher(name: name, body, path: path)
        }
    }

    private static func parseMatcher(name: String, _ map: [String: Any], path: String) throws -> CalendarMatcher {
        try requireKeys(map, allowed: [
            "title_contains", "title_regex", "location_contains", "min_duration", "max_duration",
            "calendars", "include_free", "lead",
        ], path: path)
        let regex = try string(map["title_regex"], "\(path).title_regex")
        if let regex {
            guard (try? NSRegularExpression(pattern: regex)) != nil else {
                throw RuleParseError(path: "\(path).title_regex", message: L("niepoprawne wyrażenie regularne"))
            }
        }
        let minDuration = try duration(map["min_duration"], "\(path).min_duration")
        let maxDuration = try duration(map["max_duration"], "\(path).max_duration")
        if let minDuration, let maxDuration, minDuration > maxDuration {
            throw RuleParseError(path: path, message: L("min_duration jest większe niż max_duration"))
        }
        return CalendarMatcher(
            name: name,
            titleContains: try string(map["title_contains"], "\(path).title_contains"),
            titleRegex: regex,
            locationContains: try string(map["location_contains"], "\(path).location_contains"),
            minDuration: minDuration, maxDuration: maxDuration,
            calendars: try stringSet(map["calendars"], "\(path).calendars"),
            includeFree: try bool(map["include_free"], "\(path).include_free") ?? false,
            lead: try duration(map["lead"], "\(path).lead"))
    }

    // MARK: - Typy

    private static func bool(_ raw: Any?, _ path: String) throws -> Bool? {
        guard let raw else { return nil }
        guard let value = raw as? Bool else { throw RuleParseError(path: path, message: L("oczekiwano true lub false")) }
        return value
    }

    private static func string(_ raw: Any?, _ path: String) throws -> String? {
        guard let raw else { return nil }
        guard let value = raw as? String, !value.isEmpty else {
            throw RuleParseError(path: path, message: L("oczekiwano niepustego tekstu"))
        }
        return value
    }

    private static func stringSet(_ raw: Any?, _ path: String) throws -> Set<String>? {
        guard let raw else { return nil }
        guard let list = raw as? [Any], !list.isEmpty, list.allSatisfy({ $0 is String }) else {
            throw RuleParseError(path: path, message: L("oczekiwano niepustej listy tekstów"))
        }
        return Set(list.compactMap { $0 as? String })
    }

    private static func duration(_ raw: Any?, _ path: String) throws -> Duration? {
        guard let raw else { return nil }
        guard let text = raw as? String, let value = ConfigDuration.parse(text) else {
            throw RuleParseError(path: path, message: L("oczekiwano czasu z jednostką (ms, s, m, h), np. 5m"))
        }
        return value
    }
}
