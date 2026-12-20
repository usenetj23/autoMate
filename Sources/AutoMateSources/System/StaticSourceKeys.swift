import Foundation
import AutoMateCore

/// Klucze źródeł ze stałą listą wyzwalaczy (`folder`, `hotkey`); nazwa to `t-<uuid>` wyzwalacza.
public enum FolderKeys {
    /// Wartość: `<numer>\t<JSON>`, gdzie JSON to lista zmian `{"path":…, "event":"added|modified|removed"}` ostatniej partii.
    public static func last(_ name: String) -> StateKey { StateKey("folder.\(name).last") }

    /// Rozdziela wartość klucza na numer partii i listę zmian; `nil`, gdy wartość jest uszkodzona.
    public static func parse(_ value: String) -> (sequence: Int, changes: [Change])? {
        guard let tab = value.firstIndex(of: "\t"), let sequence = Int(value[..<tab]) else { return nil }
        let json = String(value[value.index(after: tab)...])
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return nil }
        let changes = array.compactMap { item -> Change? in
            guard let path = item["path"], let kind = item["event"], let event = Change.Kind(rawValue: kind) else { return nil }
            return Change(path: path, kind: event)
        }
        return (sequence, changes)
    }

    public static func encode(sequence: Int, changes: [Change]) -> String {
        let array = changes.map { ["path": $0.path, "event": $0.kind.rawValue] }
        let data = (try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys])) ?? Data("[]".utf8)
        return "\(sequence)\t\(String(decoding: data, as: UTF8.self))"
    }

    public struct Change: Hashable, Sendable {
        public enum Kind: String, Sendable { case added, modified, removed }
        public let path: String
        public let kind: Kind
        public init(path: String, kind: Kind) {
            self.path = path
            self.kind = kind
        }
    }
}

public enum HotkeyKeys {
    public static func count(_ name: String) -> StateKey { StateKey("hotkey.\(name).count") }
}
