import AutoMateCore
import Foundation

/// Pomoc modelowi w pisaniu skryptu akcji pliku: umowa, czyszczenie odpowiedzi i lista ryzykownych konstrukcji do obejrzenia przed
/// zapisem. Czysta praca na tekście; nic nie jest wykonywane ani zapisywane bez Twojego zatwierdzenia.
public enum ScriptAuthor {
    public enum Language: String, Sendable, CaseIterable {
        case shell, appleScript, javaScript

        var fence: String { switch self { case .shell: "sh"; case .appleScript: "applescript"; case .javaScript: "javascript" } }
        var title: String { switch self { case .shell: "zsh/bash"; case .appleScript: "AppleScript"; case .javaScript: "JavaScript for Automation (JXA)" } }
    }

    private static func contract(_ language: Language) -> String {
        """
        You write \(language.title) scripts for a macOS app that runs file rules (a replacement for Hazel). The script runs on one file \
        that matched a rule.
        Contract:
        - The file path is argument 1 (`$1` in shell, `argv[0]` in AppleScript `on run argv` / JXA `run(argv)`). The environment has \
        AUTOMATE_FILE (the path), AUTOMATE_FOLDER (the folder holding the file) and AUTOMATE_RULE (the rule name).
        - Always quote paths. Never touch anything except the given file and what the request names.
        - No network access, no `sudo`, no deleting unless the request says so explicitly.
        - Reply with the script only, in one ```\(language.fence) code fence, with short comments in Polish.
        """
    }

    public static func prompt(description: String, language: Language) -> AIRequest {
        AIRequest(system: contract(language), user: description)
    }

    /// Prośba o dostosowanie istniejącego skryptu (np. napisanego pod Hazela) do tego, jak autoMate go uruchamia.
    public static func adaptPrompt(script: String, language: Language, note: String?, instruction: String) -> AIRequest {
        AIRequest(system: contract(language) + """


            You are adapting an EXISTING script written for another file-automation app (for example Hazel). Keep what it does. \
            Replace the other app's entry points with this app's contract: for AppleScript turn `on hazelProcessFile(theFile, inputAttributes)` \
            into `on run argv` and use `set theFile to POSIX file (item 1 of argv)` (or the POSIX path directly where a path is enough); \
            remove Hazel-only handlers and return values (`return true`/`false` to Hazel means nothing here, the script just ends). \
            Do not add behaviour that was not there. If something cannot be done without the other app, say so in a comment at the top.
            """,
                  user: ["Instruction: \(instruction)", note.map { "Rule note: \($0)" } ?? "", "", "Script to adapt:", "```\(language.fence)", script, "```"]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    public static func repairPrompt(description: String, script: String, error: String, language: Language) -> AIRequest {
        AIRequest(system: contract(language), user: "Request: \(description)\n\nThis script fails:\n```\(language.fence)\n\(script)\n```\nError: \(error)\n\nReturn the corrected script only.")
    }

    /// Skrypt z odpowiedzi modelu (bez ogrodzenia kodu).
    public static func clean(_ modelText: String) -> String {
        var body = modelText
        if let fence = body.range(of: "```[A-Za-z]*\\n", options: .regularExpression) {
            let rest = body[fence.upperBound...]
            body = String(rest.range(of: "```").map { rest[..<$0.lowerBound] } ?? rest)
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Konstrukcje, którym warto się przyjrzeć przed zapisem: każda najwyżej raz, w stałej kolejności.
    public static func risks(in script: String, language: Language) -> [String] {
        let text = script.replacingOccurrences(of: "¬\\s*\\n\\s*", with: " ", options: .regularExpression)
        let checks: [(String, String)] = [
            ("sudo", "\\bsudo\\b"), ("rm", "\\brm\\b"), (L("usuwanie (delete)"), "\\bdelete\\b|\\bremoveItem\\b"),
            (L("sieć (curl/wget/nc)"), "\\bcurl\\b|\\bwget\\b|\\bnc\\b|\\bssh\\b|\\bscp\\b|open\\s+location|NSURLSession"),
            ("do shell script", "do\\s+shell\\s+script|doShellScript"), ("eval", "\\beval\\b"),
            (L("zapis poza plikiem (>, tee, dd)"), "\\bdd\\b|\\btee\\b|>\\s*/"), ("osascript", "\\bosascript\\b"),
            ("keystroke/click", "\\bkeystroke\\b|\\bkey\\s+code\\b|\\bclick\\b"), ("kill/quit", "\\bkillall?\\b|\\bquit\\b"),
            (L("uprawnienia admina"), "administrator\\s+privileges"), ("chmod/chown", "\\bchmod\\b|\\bchown\\b"),
            (L("kod w kodzie (base64, python -c, bash -c)"), "\\bbase64\\b|\\b(python3?|perl|ruby|node)\\s+-[ce]\\b|\\b(ba|z)?sh\\s+-c\\b"),
            (L("uruchamianie przy starcie (launchctl, crontab)"), "\\blaunchctl\\b|\\bcrontab\\b|LaunchAgents|LaunchDaemons|login\\s+item"),
            (L("pęk kluczy (security)"), "\\bsecurity\\s+(find|dump|add|delete|unlock)"),
            (L("zabezpieczenia systemu (xattr, spctl, defaults)"), "com\\.apple\\.quarantine|\\bspctl\\b|\\bcsrutil\\b|\\bdefaults\\s+write\\b"),
            (L("masowe operacje (find -delete/-exec, xargs)"), "-delete\\b|-exec\\b|\\bxargs\\b"),
        ]
        return checks.filter { text.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) != nil }.map(\.0)
    }
}
