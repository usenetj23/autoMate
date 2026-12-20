import AutoMateFiles
import Testing
@testable import AutoMateUI

@Suite struct ScriptLexerTests {
    private func kinds(_ text: String, _ l: ScriptLanguage) -> [(TokenKind, String)] {
        let u = Array(text.utf16)
        return ScriptLexer.tokens(text, language: l).map { ($0.kind, String(decoding: u[$0.range], as: UTF16.self)) }
    }

    @Test func shellHasCommentsStringsVariablesAndKeywords() {
        let t = kinds("if [ -f \"$1\" ]; then echo 'x' # koniec\nfi", .shell)
        #expect(t.contains { $0 == (.keyword, "if") } && t.contains { $0 == (.string, "\"$1\"") })
        #expect(t.contains { $0 == (.string, "'x'") } && t.contains { $0 == (.comment, "# koniec") })
        #expect(t.contains { $0 == (.keyword, "fi") })
    }

    @Test func dollarHashInShellIsAVariableNotAComment() {
        let t = kinds("echo $#", .shell)
        #expect(t.contains { $0 == (.variable, "$#") } && !t.contains { $0.0 == .comment })
    }

    @Test func appleScriptCommentsAreBothKindsAndKeywordsIgnoreCase() {
        let t = kinds("Tell application \"Finder\" -- x\n(* blok *) end tell", .appleScript)
        #expect(t.contains { $0 == (.keyword, "Tell") } && t.contains { $0 == (.comment, "-- x") } && t.contains { $0 == (.comment, "(* blok *)") })
    }

    @Test func javaScriptHandlesLineAndBlockCommentsAndTemplates() {
        let t = kinds("const a = 12; // k\n/* b */ `s ${a}`", .javaScript)
        #expect(t.contains { $0 == (.keyword, "const") } && t.contains { $0 == (.number, "12") })
        #expect(t.contains { $0 == (.comment, "// k") } && t.contains { $0 == (.comment, "/* b */") } && t.contains { $0 == (.string, "`s ${a}`") })
    }

    @Test func unterminatedConstructsNeverCrashAndStayInBounds() {
        for l in ScriptLanguage.allCases {
            for text in ["\"abc", "'abc", "(* abc", "/* abc", "${abc", "\\", "żółć \"zażółć", ""] {
                let n = text.utf16.count
                for token in ScriptLexer.tokens(text, language: l) { #expect(token.range.lowerBound >= 0 && token.range.upperBound <= n) }
            }
        }
    }

    @Test func keywordsInsideStringsOrWordsAreNotHighlighted() {
        let t = kinds("echo \"if\" ifx", .shell)
        #expect(!t.contains { $0 == (.keyword, "if") } && !t.contains { $0.1 == "ifx" })
    }
}
