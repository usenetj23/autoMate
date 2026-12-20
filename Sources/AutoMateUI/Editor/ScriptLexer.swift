import AutoMateFiles
import Foundation

/// Rodzaj fragmentu skryptu do podświetlenia.
enum TokenKind: Equatable, Sendable { case keyword, string, comment, number, variable }

struct ScriptToken: Equatable, Sendable {
    var kind: TokenKind
    var range: Range<Int>                      // przesunięcia w jednostkach UTF-16 (zgodne z NSRange)
}

/// Prosty, odporny leksyker do podświetlania (nie parser): nigdy nie rzuca, nieznane znaki pomija, niedomknięty napis sięga końca wiersza
/// (komentarz blokowy AppleScriptu i JS: do końca tekstu).
enum ScriptLexer {
    static func tokens(_ text: String, language: ScriptLanguage) -> [ScriptToken] {
        let u = Array(text.utf16)
        var out: [ScriptToken] = []
        var i = 0
        let keywords = Self.keywords(language)
        func at(_ k: Int) -> UInt16 { k < u.count ? u[k] : 0 }
        func isWord(_ c: UInt16) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
        while i < u.count {
            let c = u[i]
            let start = i
            // komentarze
            if language == .shell, c == 35, i == 0 || !isWord(u[i - 1]) && u[i - 1] != 36 {          // # (nie $#)
                while i < u.count, u[i] != 10 { i += 1 }
                out.append(.init(kind: .comment, range: start..<i)); continue
            }
            if language == .appleScript, c == 45, at(i + 1) == 45 {                                  // --
                while i < u.count, u[i] != 10 { i += 1 }
                out.append(.init(kind: .comment, range: start..<i)); continue
            }
            if language == .appleScript, c == 40, at(i + 1) == 42 {                                  // (* … *)
                i += 2
                while i < u.count, !(u[i] == 42 && at(i + 1) == 41) { i += 1 }
                i = min(i + 2, u.count)
                out.append(.init(kind: .comment, range: start..<i)); continue
            }
            if language == .javaScript, c == 47, at(i + 1) == 47 {                                   // //
                while i < u.count, u[i] != 10 { i += 1 }
                out.append(.init(kind: .comment, range: start..<i)); continue
            }
            if language == .javaScript, c == 47, at(i + 1) == 42 {                                   // /* … */
                i += 2
                while i < u.count, !(u[i] == 42 && at(i + 1) == 47) { i += 1 }
                i = min(i + 2, u.count)
                out.append(.init(kind: .comment, range: start..<i)); continue
            }
            // napisy
            if c == 34 || (c == 39 && language != .appleScript) || (c == 96 && language == .javaScript) {
                i += 1
                while i < u.count, u[i] != c, u[i] != 10 || c == 96 {
                    if u[i] == 92, language != .shell || c == 34 { i += 1 }                           // \ (w powłoce w '…' nie ucieka)
                    i += 1
                }
                i = min(i + 1, u.count)
                out.append(.init(kind: .string, range: start..<i)); continue
            }
            // zmienne powłoki
            if language == .shell, c == 36 {
                i += 1
                if at(i) == 123 { while i < u.count, u[i] != 125, u[i] != 10 { i += 1 }; i = min(i + 1, u.count) }
                else if isWord(at(i)) { while isWord(at(i)) { i += 1 } }
                else { i += 1 }
                out.append(.init(kind: .variable, range: start..<min(i, u.count))); continue
            }
            // liczby i słowa
            if c >= 48 && c <= 57, start == 0 || !isWord(u[start - 1]) {
                while (at(i) >= 48 && at(i) <= 57) || at(i) == 46 { i += 1 }
                out.append(.init(kind: .number, range: start..<i)); continue
            }
            if isWord(c) {
                while isWord(at(i)) { i += 1 }
                let word = String(decoding: u[start..<i], as: UTF16.self)
                if keywords.contains(language == .appleScript ? word.lowercased() : word) {
                    out.append(.init(kind: .keyword, range: start..<i))
                }
                continue
            }
            i += 1
        }
        return out
    }

    static func keywords(_ language: ScriptLanguage) -> Set<String> {
        switch language {
        case .shell:
            ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "return", "exit",
             "local", "export", "echo", "cd", "test", "set", "unset", "shift", "read", "eval", "exec", "source", "trap"]
        case .appleScript:
            ["tell", "end", "if", "then", "else", "repeat", "with", "to", "on", "set", "get", "return", "try", "error", "of", "in", "the",
             "is", "not", "and", "or", "true", "false", "global", "property", "local", "display", "dialog", "notification", "do",
             "shell", "script", "activate", "delay", "exit", "using", "terms", "from", "whose", "every", "item", "file", "folder", "alias", "POSIX"].reduce(into: Set<String>()) { $0.insert($1.lowercased()) }
        case .javaScript:
            ["var", "let", "const", "function", "return", "if", "else", "for", "while", "do", "switch", "case", "break", "continue", "new",
             "this", "try", "catch", "finally", "throw", "typeof", "instanceof", "in", "of", "true", "false", "null", "undefined", "Application", "ObjC"]
        }
    }
}
