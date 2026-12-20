import Foundation

/// Treść wiadomości z `chat.db`. Nowsze systemy zostawiają kolumnę `text` pustą, a tekst trzymają w `attributedBody`
/// (serializacja „typedstream” obiektu `NSAttributedString`), więc czytamy z niej pierwszy `NSString`.
public enum MessageBody {
    /// Znacznik `+` poprzedza długość napisu; długość to jeden bajt albo `0x81` + 2 bajty, `0x82` + 4 bajty (little endian).
    public static func decode(attributedBody data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let classEnd = firstIndex(of: marker, in: bytes).map({ $0 + marker.count }) else { return nil }
        guard let plus = bytes[classEnd..<min(bytes.count, classEnd + 12)].firstIndex(of: 0x2B) else { return nil }
        var cursor = plus + 1
        guard cursor < bytes.count else { return nil }
        var length = Int(bytes[cursor])
        cursor += 1
        if length == 0x81 || length == 0x82 {
            let width = length == 0x81 ? 2 : 4
            guard cursor + width <= bytes.count else { return nil }
            length = (0..<width).reduce(0) { $0 | Int(bytes[cursor + $1]) << (8 * $1) }
            cursor += width
        }
        guard length > 0, cursor + length <= bytes.count else { return nil }
        return String(data: Data(bytes[cursor..<(cursor + length)]), encoding: .utf8)
    }

    /// Tekst z kolumny, a gdy jest pusty — z `attributedBody`. Znaki zastępcze załączników (U+FFFC) są usuwane; pusty wynik to `nil`.
    public static func text(column: String?, attributedBody: Data?) -> String? {
        if let column, let cleaned = clean(column) { return cleaned }
        return attributedBody.flatMap(decode(attributedBody:)).flatMap(clean)
    }

    private static func clean(_ text: String) -> String? {
        let trimmed = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] && Array(haystack[start..<(start + needle.count)]) == needle {
            return start
        }
        return nil
    }
}
