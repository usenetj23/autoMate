import AutoMateCore
import Foundation
import Yams

/// Błąd ścisłego parsowania `file-rules.yaml`; `path` wskazuje miejsce, np. `folders[0].rules[1].match.all[2].op`.
public struct FileRuleFileError: Error, CustomStringConvertible, Sendable {
    public let path: String
    public let message: String
    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

/// Kodek pliku `file-rules.yaml` należącego do GUI: ścisły parser i deterministyczny zapis (kolejność reguł jest ich priorytetem,
/// więc zapis jej nie zmienia).
///
/// Znany błąd w pliku (literówka w kluczu, zły typ) odrzuca cały plik. Rzecz, której ta wersja nie zna (nieznany atrybut, operator
/// albo akcja, np. z nowszej wersji), blokuje tylko tę regułę: zostaje w pamięci jako `blockedRaw` i wraca do pliku bez zmian.
public enum FileRuleFile {
    public static let currentVersion = 1

    public static func parse(yaml: String) throws -> FileRuleSet {
        if yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return FileRuleSet() }
        let root: Any?
        do { root = try Yams.load(yaml: yaml) } catch {
            throw FileRuleFileError(path: "", message: "niepoprawny YAML: \(error)")
        }
        guard let root else { return FileRuleSet() }
        guard let document = root as? [String: Any] else {
            throw FileRuleFileError(path: "", message: L("oczekiwano obiektu na najwyższym poziomie"))
        }
        try Parsing.requireKeys(document, allowed: ["version", "folders", "groups"], path: "")
        guard let version = document["version"] as? Int, version == currentVersion else {
            throw FileRuleFileError(path: "version", message: "wymagane `version: \(currentVersion)`")
        }
        var folders: [WatchedFolder] = []
        var seen = Set<UUID>()
        for (index, raw) in try Parsing.list(document["folders"], "folders").enumerated() {
            let folder = try Parsing.folder(raw, "folders[\(index)]")
            if !seen.insert(folder.id).inserted { throw Parsing.fail("folders[\(index)].id", L("powtórzony identyfikator")) }
            folders.append(folder)
        }
        let groups = try Parsing.list(document["groups"], "groups").enumerated().map { try Parsing.string($1, "groups[\($0)]") }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return FileRuleSet(folders: folders, groups: groups)
    }

    public static func encode(_ set: FileRuleSet) -> String {
        let groups = set.groups.isEmpty ? "" : "groups:\n" + set.groups.map { "  - \(Encoding.quote($0))\n" }.joined()
        if set.folders.isEmpty { return "version: \(currentVersion)\n\(groups)folders: []\n" }
        var out = "version: \(currentVersion)\n\(groups)folders:\n"
        for folder in set.folders { out += Encoding.folder(folder) }
        return out
    }
}

// MARK: - Parsowanie

/// Rzecz nieznana tej wersji: blokuje regułę, nie plik.
private struct Unsupported: Error { let reason: String }

private enum Parsing {
    static func fail(_ path: String, _ message: String) -> FileRuleFileError { FileRuleFileError(path: path, message: message) }

    static func requireKeys(_ map: [String: Any], allowed: Set<String>, path: String) throws {
        if let unknown = map.keys.filter({ !allowed.contains($0) }).sorted().first {
            throw fail(path, L("nieznany klucz '\(unknown)' (dozwolone: \(allowed.sorted().joined(separator: ", ")))"))
        }
    }

    /// YAML 1.1 czyta niecytowane `on`/`off` jako wartości logiczne, także w kluczach.
    static func object(_ raw: Any?, _ path: String) throws -> [String: Any] {
        if let map = raw as? [String: Any] { return map }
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
        if raw is NSNull { return nil }
        return try string(raw, path)
    }

    static func bool(_ raw: Any?, _ path: String, default value: Bool) throws -> Bool {
        guard let raw else { return value }
        guard let flag = raw as? Bool else { throw fail(path, L("oczekiwano true/false")) }
        return flag
    }

    static func int(_ raw: Any?, _ path: String) throws -> Int {
        guard let value = raw as? Int else { throw fail(path, L("oczekiwano liczby całkowitej")) }
        return value
    }

    static func list(_ raw: Any?, _ path: String) throws -> [Any] {
        guard let raw else { return [] }
        if raw is NSNull { return [] }
        guard let list = raw as? [Any] else { throw fail(path, L("oczekiwano listy")) }
        return list
    }

    static func uuid(_ raw: Any?, _ path: String) throws -> UUID {
        guard let text = raw as? String, let id = UUID(uuidString: text) else { throw fail(path, L("oczekiwano identyfikatora UUID")) }
        return id
    }

    // MARK: Foldery i reguły

    static func folder(_ raw: Any, _ path: String) throws -> WatchedFolder {
        let map = try object(raw, path)
        try requireKeys(map, allowed: ["id", "path", "enabled", "recursion_depth", "preview_only", "group", "rules"], path: path)
        var rules: [FileRule] = []
        var seen = Set<UUID>()
        for (index, rawRule) in try list(map["rules"], "\(path).rules").enumerated() {
            let rule = try self.rule(rawRule, "\(path).rules[\(index)]")
            if !seen.insert(rule.id).inserted { throw fail("\(path).rules[\(index)].id", L("powtórzony identyfikator")) }
            rules.append(rule)
        }
        return WatchedFolder(
            id: try uuid(map["id"], "\(path).id"), path: try string(map["path"], "\(path).path"),
            enabled: try bool(map["enabled"], "\(path).enabled", default: true),
            recursionDepth: map["recursion_depth"] == nil ? 0 : try int(map["recursion_depth"], "\(path).recursion_depth"),
            previewOnly: try bool(map["preview_only"], "\(path).preview_only", default: true),
            group: try map["group"].map { try string($0, "\(path).group") }.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }, rules: rules)
    }

    static func rule(_ raw: Any, _ path: String) throws -> FileRule {
        let map = try object(raw, path)
        try requireKeys(map, allowed: ["id", "name", "enabled", "continue", "note", "match", "actions"], path: path)
        let id = try uuid(map["id"], "\(path).id")
        let name = try string(map["name"], "\(path).name")
        let enabled = try bool(map["enabled"], "\(path).enabled", default: true)
        let cont = try bool(map["continue"], "\(path).continue", default: false)
        let note = try optionalString(map["note"], "\(path).note")
        // Nieznane tej wersji części (warunki i akcje) zbieramy razem, żeby powód blokady mówił o wszystkich; błędy
        // w znanych częściach odrzucają plik od razu.
        var reasons: [String] = []
        var conditions = ConditionNode.always
        if let rawMatch = map["match"] {
            do { conditions = try node(rawMatch, "\(path).match") } catch let unsupported as Unsupported { reasons.append(unsupported.reason) }
        }
        var actions: [FileAction] = []
        for (index, rawAction) in try list(map["actions"], "\(path).actions").enumerated() {
            do { actions.append(try action(rawAction, "\(path).actions[\(index)]")) } catch let unsupported as Unsupported {
                reasons.append(unsupported.reason)
            }
        }
        guard reasons.isEmpty else {
            // Reguła z rzeczą nieznaną tej wersji zostaje w całości (surowy YAML) i jest zablokowana.
            let dumped = (try? Yams.dump(object: map, allowUnicode: true, sortKeys: true)) ?? ""
            return FileRule(
                id: id, name: name, enabled: false, actions: [], continueMatching: cont, note: note,
                blockedReasons: reasons, blockedRaw: dumped)
        }
        return FileRule(id: id, name: name, enabled: enabled, conditions: conditions, actions: actions, continueMatching: cont, note: note)
    }

    // MARK: Warunki

    static func node(_ raw: Any, _ path: String) throws -> ConditionNode {
        let map = try object(raw, path)
        let groupKeys = map.keys.filter { ["all", "any", "none"].contains($0) }
        if !groupKeys.isEmpty {
            guard groupKeys.count == 1, map.count == 1, let mode = GroupMode(rawValue: groupKeys[0]) else {
                throw fail(path, L("grupa warunków ma dokładnie jeden klucz: all, any albo none"))
            }
            var children: [ConditionNode] = []
            for (index, child) in try list(map[groupKeys[0]], "\(path).\(groupKeys[0])").enumerated() {
                children.append(try node(child, "\(path).\(groupKeys[0])[\(index)]"))
            }
            return .group(mode, children)
        }
        return .leaf(try condition(map, path))
    }

    static func condition(_ map: [String: Any], _ path: String) throws -> Condition {
        try requireKeys(map, allowed: ["attribute", "op", "value", "not", "key"], path: path)
        let attributeName = try string(map["attribute"], "\(path).attribute")
        let opName = try string(map["op"], "\(path).op")
        guard let attribute = FileAttribute(rawValue: attributeName) else { throw Unsupported(reason: L("nieznany atrybut „\(attributeName)”")) }
        guard let op = ConditionOperator(rawValue: opName) else { throw Unsupported(reason: L("nieznany operator „\(opName)”")) }
        guard let kind = RuleSchema.valueKind(of: attribute, op) else {
            throw Unsupported(reason: L("operator „\(opName)” nie działa z atrybutem „\(attributeName)”"))
        }
        let negated = try bool(map["not"], "\(path).not", default: false)
        let key = try map["key"].map { try string($0, "\(path).key") }
        return Condition(attribute, op, try value(map["value"], kind, "\(path).value"), negated: negated, key: key)
    }

    static func value(_ raw: Any?, _ kind: ValueKind, _ path: String) throws -> ConditionValue {
        switch kind {
        case .none:
            guard raw == nil else { throw fail(path, L("ten operator nie przyjmuje wartości")) }
            return .none
        case .text, .script:
            return .text(try string(raw, path))
        case .location:
            let m = try object(raw, path)
            try requireKeys(m, allowed: ["lat", "lon", "radius_m"], path: path)
            func number(_ key: String) throws -> Double {
                switch m[key] {
                case let d as Double: return d
                case let i as Int: return Double(i)
                default: throw fail("\(path).\(key)", L("oczekiwano liczby"))
                }
            }
            return .location(latitude: try number("lat"), longitude: try number("lon"), radiusMeters: try number("radius_m"))
        case .size, .colorLabel, .count, .timeOfDay:
            return .number(Int64(try int(raw, path)))
        case .duration:
            let map = try object(raw, path)
            try requireKeys(map, allowed: ["amount", "unit"], path: path)
            let unitName = try string(map["unit"], "\(path).unit")
            guard let unit = RelativeUnit(rawValue: unitName) else {
                throw fail("\(path).unit", L("nieznana jednostka '\(unitName)' (dozwolone: \(RelativeUnit.allCases.map(\.rawValue).joined(separator: ", ")))"))
            }
            return .duration(RelativeDuration(amount: try int(map["amount"], "\(path).amount"), unit: unit))
        case .date:
            let text = try string(raw, path)
            guard let date = DateCoding.parse(text) else { throw fail(path, L("oczekiwano daty w postaci 2026-11-06T12:00:00Z")) }
            return .date(date)
        }
    }

    // MARK: Akcje

    static func action(_ raw: Any, _ path: String) throws -> FileAction {
        let map = try object(raw, path)
        guard map.count == 1, let (kind, body) = map.first else { throw fail(path, L("akcja to obiekt z jednym kluczem (rodzaj akcji)")) }
        let here = "\(path).\(kind)"
        switch kind {
        case "move", "copy":
            let m = try object(body, here)
            try requireKeys(m, allowed: ["to", "conflict", "throw_away_duplicate", "keep_parent_folder", "keep_relative_path"], path: here)
            let destination = FilePattern(try string(m["to"], "\(here).to"))
            let conflict = try self.conflict(m["conflict"], "\(here).conflict")
            let options = PlacementOptions(
                throwAwayDuplicate: try bool(m["throw_away_duplicate"], "\(here).throw_away_duplicate", default: false),
                keepParentFolder: try bool(m["keep_parent_folder"], "\(here).keep_parent_folder", default: false),
                keepRelativePath: try bool(m["keep_relative_path"], "\(here).keep_relative_path", default: false))
            return kind == "move" ? .move(destination: destination, conflict: conflict, options: options) : .copy(destination: destination, conflict: conflict, options: options)
        case "rename":
            let m = try object(body, here)
            try requireKeys(m, allowed: ["pattern", "conflict"], path: here)
            return .rename(pattern: FilePattern(try string(m["pattern"], "\(here).pattern")), conflict: try conflict(m["conflict"], "\(here).conflict"))
        case "trash":
            if let m = body as? [String: Any], !m.isEmpty { throw fail(here, L("akcja trash nie ma parametrów")) }
            return .trash
        case "delete_from_trash":
            if let m = body as? [String: Any], !m.isEmpty { throw fail(here, L("akcja delete_from_trash nie ma parametrów")) }
            return .deleteFromTrash
        case "color":
            return .setColorLabel(ColorLabel(try int(body, here)))
        case "add_tags", "remove_tags":
            guard let items = body as? [Any] else { throw fail(here, L("oczekiwano listy tagów")) }
            let tags = try items.enumerated().map { try string($1, "\(here)[\($0)]") }
            return kind == "add_tags" ? .addTags(tags) : .removeTags(tags)
        case "unarchive":
            if body is NSNull { return .unarchive(destination: nil) }
            let m = try object(body, here)
            try requireKeys(m, allowed: ["to"], path: here)
            return .unarchive(destination: try optionalString(m["to"], "\(here).to").map(FilePattern.init))
        case "open":
            if let text = body as? String {
                guard text == "default" else { throw fail(here, L("oczekiwano `default` albo {app: identyfikator}")) }
                return .open(.defaultApp, bringToFront: true)
            }
            let m = try object(body, here)
            try requireKeys(m, allowed: ["app", "bring_to_front"], path: here)
            let front = try bool(m["bring_to_front"], "\(here).bring_to_front", default: true)
            guard m["app"] != nil else { return .open(.defaultApp, bringToFront: front) }
            return .open(.bundleIdentifier(try string(m["app"], "\(here).app")), bringToFront: front)
        case "shortcut":
            return .runShortcut(name: try string(body, here))
        case "script":
            return .runScript(try script(body, here))
        case "subfolder":
            return .sortIntoSubfolder(FilePattern(try string(body, here)))
        case "photos":
            if body is NSNull { return .importToPhotos(album: nil) }
            let m = try object(body, here)
            try requireKeys(m, allowed: ["album"], path: here)
            return .importToPhotos(album: try optionalString(m["album"], "\(here).album"))
        case "comment":
            return .system(.addComment(try string(body, here)))
        case "hide_extension":
            return .system(.setExtensionHidden(try bool(body, here, default: true)))
        case "lock":
            return .system(.setLocked(try bool(body, here, default: true)))
        case "archive":
            return .system(.archive)
        case "show_in_finder":
            return .system(.showInFinder)
        case "alias":
            if body is NSNull { return .system(.makeAlias(destination: nil)) }
            let m = try object(body, here)
            try requireKeys(m, allowed: ["to"], path: here)
            return .system(.makeAlias(destination: try optionalString(m["to"], "\(here).to").map(FilePattern.init)))
        case "import_music":
            return .system(.importToMusic)
        case "import_tv":
            return .system(.importToTV)
        case "automator":
            return .system(.runAutomator(path: try string(body, here)))
        case "pause":
            return .system(.pause(seconds: try int(body, here)))
        case "notify":
            let m = try object(body, here)
            try requireKeys(m, allowed: ["title", "body"], path: here)
            return .system(.notify(title: try optionalString(m["title"], "\(here).title") ?? "", body: try optionalString(m["body"], "\(here).body") ?? ""))
        case "ignore":
            return .system(.ignore)
        case "sync":
            let m = try object(body, here)
            try requireKeys(m, allowed: ["to"], path: here)
            return .system(.syncTo(destination: FilePattern(try string(m["to"], "\(here).to"))))
        case "upload":
            return .system(.upload(url: try string(body, here)))
        case "run_rules_on_contents":
            return .system(.runRulesOnContents)
        default:
            throw Unsupported(reason: L("nieznana akcja „\(kind)”"))
        }
    }

    static func script(_ body: Any, _ here: String) throws -> ScriptAction {
        let m = try object(body, here)
        try requireKeys(m, allowed: ["language", "shell", "inline", "file"], path: here)
        let languageName = try string(m["language"], "\(here).language")
        guard let language = ScriptLanguage(rawValue: languageName == "applescript" ? "appleScript" : languageName == "javascript" ? "javaScript" : languageName) else {
            throw fail("\(here).language", L("nieznany język '\(languageName)' (dozwolone: shell, applescript, javascript)"))
        }
        let inline = try optionalString(m["inline"], "\(here).inline"), file = try optionalString(m["file"], "\(here).file")
        let content: ScriptBody
        switch (inline, file) {
        case (let text?, nil): content = .inline(text)
        case (nil, let path?): content = .file(path)
        default: throw fail(here, L("podaj dokładnie jedno z: inline, file"))
        }
        let shell = try optionalString(m["shell"], "\(here).shell") ?? ScriptAction.defaultShell
        let script = ScriptAction(language: language, shell: shell, body: content)
        if language == .shell, !ScriptAction.allowedShells.contains(shell) { throw fail("\(here).shell", script.problem ?? L("niedozwolona powłoka")) }
        return script
    }

    static func conflict(_ raw: Any?, _ path: String) throws -> ConflictPolicy {
        guard let raw else { return .number }
        let name = try string(raw, path)
        guard let policy = ConflictPolicy(rawValue: name) else { throw Unsupported(reason: L("nieznana polityka kolizji „\(name)”")) }
        return policy
    }
}

/// Daty w pliku: ISO 8601 w UTC z dokładnością do sekundy (ułamki są obcinane przy zapisie).
private enum DateCoding {
    static func parse(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - Zapis

private enum Encoding {
    /// Tekst zawsze w cudzysłowie (ucieczki jak w JSON), więc `on`, `12:30`, `-` są bezpieczne.
    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let s where needsEscape(s.value): out += String(format: "\\u%04X", s.value)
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

    static func folder(_ folder: WatchedFolder) -> String {
        var out = "  - id: \(folder.id.uuidString)\n"
        out += "    path: \(quote(folder.path))\n    enabled: \(folder.enabled)\n"
        out += "    recursion_depth: \(folder.recursionDepth)\n    preview_only: \(folder.previewOnly)\n"
        if let group = folder.group, !group.trimmingCharacters(in: .whitespaces).isEmpty { out += "    group: \(quote(group))\n" }
        if folder.rules.isEmpty { return out + "    rules: []\n" }
        out += "    rules:\n"
        for rule in folder.rules { out += self.rule(rule) }
        return out
    }

    static func rule(_ rule: FileRule) -> String {
        if let raw = rule.blockedRaw, rule.isBlocked {
            // Zablokowana reguła wraca do pliku bez zmian: pierwszy wiersz z „- ”, reszta wcięta.
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
            return lines.enumerated().map { ($0 == 0 ? "      - " : "        ") + $1 + "\n" }.joined()
        }
        var out = "      - id: \(rule.id.uuidString)\n        name: \(quote(rule.name))\n        enabled: \(rule.enabled)\n"
        out += "        continue: \(rule.continueMatching)\n"
        if let note = rule.note { out += "        note: \(quote(note))\n" }
        out += matchBlock(rule.conditions)
        if rule.actions.isEmpty { return out + "        actions: []\n" }
        out += "        actions:\n"
        for action in rule.actions { out += "          - \(self.action(action))\n" }
        return out
    }

    static func matchBlock(_ node: ConditionNode) -> String {
        switch node {
        case .leaf(let condition): "        match: \(flow(condition))\n"
        case .group(let mode, let children): "        match:\n" + groupMap(mode, children, indent: 10)
        }
    }

    /// Grupa jako klucz mapy (`all:` z listą dzieci) na zadanym wcięciu.
    private static func groupMap(_ mode: GroupMode, _ children: [ConditionNode], indent: Int) -> String {
        let pad = String(repeating: " ", count: indent)
        if children.isEmpty { return "\(pad)\(mode.rawValue): []\n" }
        return "\(pad)\(mode.rawValue):\n" + children.map { listItem($0, indent: indent + 2) }.joined()
    }

    private static func listItem(_ node: ConditionNode, indent: Int) -> String {
        let pad = String(repeating: " ", count: indent)
        switch node {
        case .leaf(let condition):
            return "\(pad)- \(flow(condition))\n"
        case .group(let mode, let children):
            if children.isEmpty { return "\(pad)- \(mode.rawValue): []\n" }
            return "\(pad)- \(mode.rawValue):\n" + children.map { listItem($0, indent: indent + 4) }.joined()
        }
    }

    static func flow(_ condition: Condition) -> String {
        var parts = ["attribute: \(condition.attribute.rawValue)", "op: \(condition.op.rawValue)"]
        if let key = condition.key { parts.append("key: \(quote(key))") }
        switch condition.value {
        case .none: break
        case .text(let text): parts.append("value: \(quote(text))")
        case .number(let number): parts.append("value: \(number)")
        case .duration(let duration): parts.append("value: {amount: \(duration.amount), unit: \(duration.unit.rawValue)}")
        case .date(let date): parts.append("value: \(quote(DateCoding.format(date)))")
        case .location(let lat, let lon, let radius): parts.append("value: {lat: \(lat), lon: \(lon), radius_m: \(radius)}")
        }
        if condition.negated { parts.append("not: true") }
        return "{" + parts.joined(separator: ", ") + "}"
    }

    static func action(_ action: FileAction) -> String {
        func conflict(_ policy: ConflictPolicy) -> String { ", conflict: \(policy.rawValue)" }
        func placement(_ options: PlacementOptions) -> String {
            (options.throwAwayDuplicate ? ", throw_away_duplicate: true" : "") + (options.keepParentFolder ? ", keep_parent_folder: true" : "")
                + (options.keepRelativePath ? ", keep_relative_path: true" : "")
        }
        switch action {
        case .move(let to, let policy, let options): return "move: {to: \(quote(to.raw))\(conflict(policy))\(placement(options))}"
        case .copy(let to, let policy, let options): return "copy: {to: \(quote(to.raw))\(conflict(policy))\(placement(options))}"
        case .rename(let pattern, let policy): return "rename: {pattern: \(quote(pattern.raw))\(conflict(policy))}"
        case .trash: return "trash: {}"
        case .deleteFromTrash: return "delete_from_trash: {}"
        case .system(let system):
            switch system {
            case .addComment(let text): return "comment: \(quote(text))"
            case .setExtensionHidden(let hidden): return "hide_extension: \(hidden)"
            case .setLocked(let locked): return "lock: \(locked)"
            case .archive: return "archive: {}"
            case .showInFinder: return "show_in_finder: {}"
            case .makeAlias(let to): return to.map { "alias: {to: \(quote($0.raw))}" } ?? "alias: {}"
            case .importToMusic: return "import_music: {}"
            case .importToTV: return "import_tv: {}"
            case .runAutomator(let path): return "automator: \(quote(path))"
            case .pause(let seconds): return "pause: \(seconds)"
            case .notify(let title, let body): return "notify: {title: \(quote(title)), body: \(quote(body))}"
            case .ignore: return "ignore: {}"
            case .syncTo(let to): return "sync: {to: \(quote(to.raw))}"
            case .upload(let url): return "upload: \(quote(url))"
            case .runRulesOnContents: return "run_rules_on_contents: {}"
            }
        case .setColorLabel(let label): return "color: \(label.number)"
        case .addTags(let tags): return "add_tags: [\(tags.map(quote).joined(separator: ", "))]"
        case .removeTags(let tags): return "remove_tags: [\(tags.map(quote).joined(separator: ", "))]"
        case .unarchive(let to): return to.map { "unarchive: {to: \(quote($0.raw))}" } ?? "unarchive: {}"
        case .open(.defaultApp, let front): return front ? "open: default" : "open: {bring_to_front: false}"
        case .open(.bundleIdentifier(let id), let front): return "open: {app: \(quote(id))\(front ? "" : ", bring_to_front: false")}"
        case .runShortcut(let name): return "shortcut: \(quote(name))"
        case .sortIntoSubfolder(let pattern): return "subfolder: \(quote(pattern.raw))"
        case .importToPhotos(let album): return album.map { "photos: {album: \(quote($0))}" } ?? "photos: {}"
        case .runScript(let script):
            let language = script.language == .appleScript ? "applescript" : script.language == .javaScript ? "javascript" : "shell"
            let shell = script.language == .shell && script.shell != ScriptAction.defaultShell ? ", shell: \(quote(script.shell))" : ""
            switch script.body {
            case .inline(let text): return "script: {language: \(language)\(shell), inline: \(quote(text))}"
            case .file(let path): return "script: {language: \(language)\(shell), file: \(quote(path))}"
            }
        }
    }
}
