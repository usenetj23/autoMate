import Foundation
import CoreAudio

/// Przygotowanie tekstu dla `say`. Tekst pochodzi z zewnątrz (treść wiadomości), więc: polecenia osadzone w mowie (`[[volm 0.0]]`,
/// `[[rate 900]]`, `[[inpt TUNE]]`) są neutralizowane, znaki sterujące i nowe linie zamieniają się w odstępy, a długość jest ograniczona
/// (akcja ma limit czasu, a czytanie długiego tekstu blokowałoby łańcuch akcji).
public enum SpeechText {
    public static let maxLength = 400

    /// `nil`, gdy po oczyszczeniu nie zostaje nic do powiedzenia.
    public static func prepare(_ text: String) -> String? {
        let defused = text.replacingOccurrences(of: "[[", with: "[ [")
        var out = ""
        var pendingSpace = false
        for scalar in defused.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.unicodeScalars.append(scalar)
        }
        guard !out.isEmpty else { return nil }
        guard out.count > maxLength else { return out }
        return String(out.prefix(maxLength)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Zamiana UID urządzenia wyjścia audio (stabilny identyfikator zapisany w wyzwalaczu) na `AudioDeviceID`, którego oczekuje `say -a`.
public enum SystemAudioOutputs {
    /// `nil`, gdy urządzenia nie ma (np. słuchawki są rozłączone).
    public static func deviceID(forUID uid: String) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var cfUID = uid as CFString
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}

/// Głos syntezatora z listy `say -v ?`.
public struct SpeechVoice: Equatable, Sendable {
    public var name: String
    public var language: String
    public init(name: String, language: String) {
        self.name = name
        self.language = language
    }
}

public enum SpeechVoiceList {
    /// Parsuje wyjście `say -v ?` (nazwa, kilka spacji, język `xx_YY`, `#` i próbka).
    public static func parse(_ output: String) -> [SpeechVoice] {
        guard let regex = try? NSRegularExpression(pattern: #"^(.+?)\s+([a-z]{2,3}_[A-Za-z0-9]{2,})\s+#"#) else { return [] }
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let text = String(line)
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let name = Range(match.range(at: 1), in: text), let language = Range(match.range(at: 2), in: text) else { return nil }
            return SpeechVoice(name: text[name].trimmingCharacters(in: .whitespaces), language: String(text[language]))
        }
    }

    /// Polskie głosy najpierw, reszta alfabetycznie.
    public static func sorted(_ voices: [SpeechVoice]) -> [SpeechVoice] {
        voices.sorted { a, b in
            let pa = a.language.hasPrefix("pl"), pb = b.language.hasPrefix("pl")
            if pa != pb { return pa }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
