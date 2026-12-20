import AutoMateCore
import AppKit
import AutoMateSources

extension HotKey {
    /// Skrót z naciśnięcia klawisza w polu nagrywania; `nil`, gdy brak ⌘, ⌃ albo ⌥ (sam klawisz lub ⇧ przechwyciłby pisanie).
    public static func captured(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags) -> HotKey? {
        var mask = 0
        if flags.contains(.command) { mask |= command }
        if flags.contains(.shift) { mask |= shift }
        if flags.contains(.option) { mask |= option }
        if flags.contains(.control) { mask |= control }
        guard mask & (command | option | control) != 0, keyCode < 128 else { return nil }
        let name = keyName(keyCode: keyCode, characters: characters)
        guard !name.isEmpty else { return nil }
        var label = ""
        if mask & control != 0 { label += "⌃" }
        if mask & option != 0 { label += "⌥" }
        if mask & shift != 0 { label += "⇧" }
        if mask & command != 0 { label += "⌘" }
        return HotKey(keyCode: Int(keyCode), modifiers: mask, label: label + name)
    }

    private static let special: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: L("Spacja"), 51: "⌫", 53: "⎋", 71: "⌧", 76: "⌅", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘",
        121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12",
    ]

    private static func keyName(keyCode: UInt16, characters: String?) -> String {
        if let name = special[keyCode] { return name }
        let text = (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return text.count == 1 ? text : ""
    }
}
