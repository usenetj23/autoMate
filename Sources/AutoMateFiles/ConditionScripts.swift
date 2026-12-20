import Foundation

/// Uruchamia skrypt będący warunkiem (`passesShell|AppleScript|JavaScript`): plik przechodzi, gdy skrypt kończy się kodem 0.
/// `nil` = nie udało się ocenić (limit czasu, błąd uruchomienia) → warunek „nieznany”, czyli nie pasuje (także zanegowany).
public protocol ConditionScriptRunning: Sendable {
    func passes(language: ScriptLanguage, script: String, path: String, rule: String) -> Bool?
}

public struct SystemConditionScriptRunner: ConditionScriptRunning {
    public static let timeout: TimeInterval = 10
    private let runner: any FileProcessRunning

    public init(runner: any FileProcessRunning = SystemFileProcessRunner()) { self.runner = runner }

    public func passes(language: ScriptLanguage, script: String, path: String, rule: String) -> Bool? {
        let directory = NSTemporaryDirectory() + "automate-cond-\(UUID().uuidString)"
        do { try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let ext = language == .shell ? "sh" : language == .appleScript ? "applescript" : "js"
        let file = directory + "/condition." + ext
        guard FileManager.default.createFile(atPath: file, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else { return nil }
        var arguments: [String] = []
        let executable: String
        switch language {
        case .shell: executable = ScriptAction.defaultShell
        case .appleScript: executable = "/usr/bin/osascript"
        case .javaScript: executable = "/usr/bin/osascript"; arguments += ["-l", "JavaScript"]
        }
        arguments += [file, path]
        let environment = ["AUTOMATE_FILE": path, "AUTOMATE_FOLDER": (path as NSString).deletingLastPathComponent, "AUTOMATE_RULE": rule]
        guard let result = try? runner.run(executable, arguments, environment: environment, timeout: Self.timeout), !result.timedOut else { return nil }
        return result.status == 0
    }
}
