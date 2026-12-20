import Foundation
import AutoMateCore
import Yams

/// Błąd parsowania z ścieżką do miejsca w pliku, np. `rules[2].when.all[1]`.
public struct RuleParseError: Error, Equatable, CustomStringConvertible {
    public let path: String
    public let message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }

    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

public enum RuleParser {
    public static func parse(yaml: String) throws -> [Rule] {
        let root: Any?
        do { root = try Yams.load(yaml: yaml) } catch {
            throw RuleParseError(path: "", message: "niepoprawny YAML: \(error)")
        }
        guard let document = root as? [String: Any], let list = document["rules"] as? [Any] else {
            throw RuleParseError(path: "rules", message: L("oczekiwano listy reguł pod kluczem 'rules'"))
        }
        var seen: Set<String> = []
        return try list.enumerated().map { index, item in
            let rule = try parseRule(item, path: "rules[\(index)]")
            guard seen.insert(rule.name).inserted else {
                throw RuleParseError(path: "rules[\(index)].name", message: L("nazwa '\(rule.name)' już istnieje"))
            }
            return rule
        }
    }

    // MARK: - Reguła

    private static func parseRule(_ raw: Any, path: String) throws -> Rule {
        guard let map = raw as? [String: Any] else {
            throw RuleParseError(path: path, message: L("oczekiwano obiektu"))
        }
        let allowed: Set<String> = ["name", "when", "for", "run_on_start", "on_enter", "on_exit"]
        if let unknown = map.keys.filter({ !allowed.contains($0) }).sorted().first {
            throw RuleParseError(
                path: "\(path).\(unknown)",
                message: L("nieznany klucz '\(unknown)' (dozwolone: \(allowed.sorted().joined(separator: ", ")))"))
        }
        guard let name = map["name"] as? String, !name.isEmpty else {
            throw RuleParseError(path: "\(path).name", message: L("wymagana niepusta nazwa"))
        }
        guard let when = map["when"] else {
            throw RuleParseError(path: "\(path).when", message: L("wymagany warunek"))
        }
        let condition = try parseCondition(when, path: "\(path).when")
        let hold = try map["for"].map { try parseDuration($0, path: "\(path).for") }
        let onEnter = try parseActions(map["on_enter"], path: "\(path).on_enter")
        let onExit = try parseActions(map["on_exit"], path: "\(path).on_exit")
        guard !onEnter.isEmpty || !onExit.isEmpty else {
            throw RuleParseError(path: path, message: L("reguła musi mieć on_enter lub on_exit"))
        }
        var runOnStart = false
        if let raw = map["run_on_start"] {
            guard let flag = raw as? Bool else {
                throw RuleParseError(path: "\(path).run_on_start", message: L("oczekiwano true lub false"))
            }
            runOnStart = flag
        }
        return Rule(
            name: name, when: condition, hold: hold,
            runOnStart: runOnStart,
            onEnter: onEnter, onExit: onExit)
    }

    // MARK: - Warunki

    private static func parseCondition(_ raw: Any, path: String) throws -> Condition {
        guard let map = raw as? [String: Any] else {
            throw RuleParseError(path: path, message: L("oczekiwano obiektu warunku"))
        }
        let combinators = ["all", "any", "not"].filter { map[$0] != nil }
        if !combinators.isEmpty {
            guard combinators.count == 1, map.count == 1 else {
                throw RuleParseError(path: path, message: L("all/any/not nie łączą się z innymi kluczami"))
            }
            switch combinators[0] {
            case "all": return .all(try parseList(map["all"], path: "\(path).all"))
            case "any": return .any(try parseList(map["any"], path: "\(path).any"))
            default: return .not(try parseCondition(map["not"]!, path: "\(path).not"))
            }
        }
        guard let key = map["key"] as? String, !key.isEmpty else {
            throw RuleParseError(path: path, message: L("warunek wymaga 'key' albo all/any/not"))
        }
        let operators = Condition.Operator.allCases.filter { map[$0.rawValue] != nil }
        guard operators.count == 1, map.count == 2 else {
            throw RuleParseError(path: path, message: L("warunek na '\(key)' wymaga dokładnie jednego operatora: ")
                + Condition.Operator.allCases.map(\.rawValue).joined(separator: ", "))
        }
        let op = operators[0]
        guard let value = value(from: map[op.rawValue] as Any) else {
            throw RuleParseError(path: path, message: L("nieobsługiwana wartość dla '\(op.rawValue)'"))
        }
        guard operandIsValid(value, for: op) else {
            throw RuleParseError(path: path, message: L("operator '\(op.rawValue)' nie przyjmuje tej wartości: ")
                + L("porównania wymagają liczby lub daty, contains tekstu, exists wartości true/false"))
        }
        return .compare(key: StateKey(key), op: op, value: value)
    }

    private static func operandIsValid(_ value: StateValue, for op: Condition.Operator) -> Bool {
        switch (op, value) {
        case (.gt, .int), (.gt, .double), (.gt, .date),
             (.gte, .int), (.gte, .double), (.gte, .date),
             (.lt, .int), (.lt, .double), (.lt, .date),
             (.lte, .int), (.lte, .double), (.lte, .date): true
        case (.contains, .string), (.exists, .bool): true
        case (.is, _), (.isNot, _): true
        default: false
        }
    }

    private static func parseList(_ raw: Any?, path: String) throws -> [Condition] {
        guard let list = raw as? [Any] else {
            throw RuleParseError(path: path, message: L("oczekiwano listy warunków"))
        }
        return try list.enumerated().map { try parseCondition($1, path: "\(path)[\($0)]") }
    }

    private static func value(from raw: Any) -> StateValue? {
        switch raw {
        case let v as Bool: .bool(v)
        case let v as Int: .int(v)
        case let v as Double: .double(v)
        case let v as String: .string(v)
        case let v as Date: .date(v)
        case let v as [Any]:
            v.allSatisfy { $0 is String || $0 is Int || $0 is Double || $0 is Bool }
                ? .set(Set(v.map { String(describing: $0) })) : nil
        default: nil
        }
    }

    // MARK: - Czas i akcje

    private static func parseDuration(_ raw: Any, path: String) throws -> Duration {
        guard let text = raw as? String, let duration = ConfigDuration.parse(text) else {
            throw RuleParseError(path: path, message: L("oczekiwano czasu z jednostką (ms, s, m, h), np. 30s, do 30 dni"))
        }
        return duration
    }

    private static func parseActions(_ raw: Any?, path: String) throws -> [ActionSpec] {
        guard let raw else { return [] }
        guard let list = raw as? [Any] else {
            throw RuleParseError(path: path, message: L("oczekiwano listy akcji"))
        }
        return try list.enumerated().map { try parseAction($1, path: "\(path)[\($0)]") }
    }

    private static func parseAction(_ raw: Any, path: String) throws -> ActionSpec {
        guard let map = raw as? [String: Any], map.count == 1, let (kind, body) = map.first else {
            throw RuleParseError(path: path, message: L("akcja to obiekt z jednym kluczem: shortcut, applescript, notify, intermezzo lub engf"))
        }
        func nonEmpty(_ value: Any?) -> String? {
            guard let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return text
        }
        func only(_ spec: [String: Any], _ allowed: Set<String>) -> Bool { Set(spec.keys).isSubset(of: allowed) }
        switch (kind, body) {
        case ("shortcut", let name as String):
            if let name = nonEmpty(name) { return .shortcut(name: name, input: nil) }
        case ("shortcut", let spec as [String: Any]):
            guard only(spec, ["name", "input"]), let name = nonEmpty(spec["name"]) else { break }
            if let input = spec["input"] {
                guard let input = input as? String else { break }
                return .shortcut(name: name, input: input)
            }
            return .shortcut(name: name, input: nil)
        case ("applescript", let source as String):
            if let source = nonEmpty(source) { return .appleScript(source) }
        case ("intermezzo", let command as String):
            if let normalized = IntermezzoCommand.normalize(command) { return .intermezzo(path: normalized) }
        case ("engf", let command as String):
            if let normalized = EngfCommand.normalize(command) { return .engf(command: normalized) }
        case ("notify", let spec as [String: Any]):
            guard only(spec, ["title", "body"]), let title = nonEmpty(spec["title"]) else { break }
            if let body = spec["body"] {
                guard let body = body as? String else { break }
                return .notification(title: title, body: body)
            }
            return .notification(title: title, body: nil)
        default: break
        }
        throw RuleParseError(path: path, message: L("niepoprawna akcja '\(kind)'"))
    }
}
