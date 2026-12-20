import Foundation
import Testing
@testable import AutoMateFiles

private let folderID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// Runner, który zapisuje wywołania i w trakcie wywołania czyta plik skryptu (po zakończeniu jest już usunięty).
private final class CapturingRunner: FileProcessRunning, @unchecked Sendable {
    struct Call { var executable: String; var arguments: [String]; var environment: [String: String]; var script: String?; var scriptMode: Int? }
    private let lock = NSLock()
    private(set) var calls: [Call] = []
    var result = FileProcessResult(status: 0, output: "", timedOut: false)

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> FileProcessResult {
        try run(executable, arguments, environment: [:], timeout: timeout)
    }

    func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) throws -> FileProcessResult {
        let scriptPath = arguments.first { $0.contains("automate-scripts-") }
        let script = scriptPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        let mode = scriptPath.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.posixPermissions] as? Int }
        lock.withLock { calls.append(Call(executable: executable, arguments: arguments, environment: environment, script: script, scriptMode: mode)) }
        return result
    }
}

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let runner = CapturingRunner()
    let executor: FileActionExecutor
    let planner: FilePlanner

    init() throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        let operations = FSBoxOperations(trashFolder: box.path("kosz"))
        executor = FileActionExecutor(operations: operations, runner: runner, history: history, now: { t0 })
        planner = FilePlanner(exists: { operations.exists($0) })
    }

    func run(_ action: FileAction, on path: String, dryRun: Bool = false) throws -> ActionOutcome {
        let rule = FileRule(name: "Moja reguła", actions: [action])
        var reserved = Set<String>()
        let plan = planner.plan(rule, for: try SystemFileAttributes().read(path: path), now: t0, reserved: &reserved)
        return executor.execute(plan, rule: rule, folderID: folderID, dryRun: dryRun)[0]
    }
}

private func shell(_ body: String, shell: String = "/bin/zsh") -> FileAction { .runScript(ScriptAction(language: .shell, shell: shell, body: .inline(body))) }

// MARK: - Model i walidacja

@Suite struct ScriptActionModelTests {
    @Test func kindNames() {
        #expect(FileAction.runShortcut(name: "X").kindName == "runShortcut")
        #expect(shell("echo").kindName == "runScript")
    }

    @Test func shortcutNamesAreValidated() {
        #expect(FileAction.runShortcut(name: "Convert To JPEG").problem == nil)
        #expect(FileAction.runShortcut(name: "   ").problem != nil)
        #expect(FileAction.runShortcut(name: "-rm").problem != nil)                // nazwa jak opcja polecenia
        #expect(FileAction.runShortcut(name: "a\nb").problem != nil)
    }

    @Test func scriptsAreValidated() {
        #expect(shell("echo \"$1\"").problem == nil)
        #expect(shell("   ").problem != nil)
        #expect(shell("echo", shell: "/usr/bin/evil").problem != nil)              // tylko zsh, bash i sh
        #expect(shell("echo", shell: "/bin/bash").problem == nil && shell("echo", shell: "/bin/sh").problem == nil)
        #expect(FileAction.runScript(ScriptAction(language: .appleScript, shell: "/bin/zsh", body: .file("~/x.applescript"))).problem == nil)
        #expect(FileAction.runScript(ScriptAction(language: .appleScript, shell: "/bin/zsh", body: .file("wzgledna/x.applescript"))).problem != nil)
        #expect(FileAction.runScript(ScriptAction(language: .javaScript, shell: "/bin/zsh", body: .inline(String(repeating: "x", count: 200_000)))).problem != nil)
    }
}

// MARK: - Plik YAML

@Suite struct ScriptActionFileTests {
    private func roundTrip(_ actions: [FileAction]) throws -> [FileAction] {
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: actions)])])
        let yaml = FileRuleFile.encode(set)
        let parsed = try FileRuleFile.parse(yaml: yaml)
        #expect(parsed == set, "\(yaml)")
        return parsed.folders[0].rules[0].actions
    }

    @Test func shortcutsAndScriptsSurviveTheFile() throws {
        let tricky = "echo \"$1\" # żółć\n  if [ -n \"$X\" ]; then echo 'a: b'; fi\n"
        let actions: [FileAction] = [
            .runShortcut(name: "Convert \"To\" JPEG"),
            shell(tricky),
            .runScript(ScriptAction(language: .shell, shell: "/bin/bash", body: .file("~/bin/hazel-run.sh"))),
            .runScript(ScriptAction(language: .appleScript, shell: "/bin/zsh", body: .inline("on run argv\nreturn 1\nend run"))),
            .runScript(ScriptAction(language: .javaScript, shell: "/bin/zsh", body: .file("/tmp/x.js"))),
        ]
        #expect(try roundTrip(actions) == actions)
    }

    @Test func handWrittenFormsParse() throws {
        let yaml = """
        version: 1
        folders:
          - id: 11111111-1111-1111-1111-111111111111
            path: /tmp/x
            rules:
              - id: 22222222-2222-2222-2222-222222222222
                name: R
                match: {attribute: name, op: contains, value: "a"}
                actions:
                  - shortcut: "Nazwa Skrótu"
                  - script: {language: shell, inline: "echo hi"}
                  - script: {language: applescript, file: "~/s.applescript"}
        """
        let actions = try FileRuleFile.parse(yaml: yaml).folders[0].rules[0].actions
        #expect(actions == [
            .runShortcut(name: "Nazwa Skrótu"), shell("echo hi"),
            .runScript(ScriptAction(language: .appleScript, shell: "/bin/zsh", body: .file("~/s.applescript"))),
        ])
    }

    @Test func malformedScriptsAreRejectedWithAPath() {
        let head = "version: 1\nfolders:\n  - id: 11111111-1111-1111-1111-111111111111\n    path: /tmp/x\n    rules:\n      - id: 22222222-2222-2222-2222-222222222222\n        name: R\n        match: {attribute: name, op: contains, value: a}\n        actions:\n"
        for bad in ["script: {language: shell}", "script: {language: ruby, inline: x}", "script: {language: shell, inline: x, file: y}", "script: {language: shell, inline: x, shell: /bin/csh}", "shortcut: 5"] {
            #expect((try? FileRuleFile.parse(yaml: head + "          - \(bad)\n")) == nil, "\(bad)")
        }
    }
}

// MARK: - Planista i wykonawca

@Suite struct ScriptActionExecutionTests {
    @Test func aShortcutIsRunWithTheFileAsInputAndNoShell() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.heic")
        let outcome = try rig.run(.runShortcut(name: "Convert To JPEG"), on: file)
        #expect(outcome.status == .applied)
        let call = try #require(rig.runner.calls.first)
        #expect(call.executable == "/usr/bin/shortcuts")
        #expect(call.arguments == ["run", "Convert To JPEG", "--input-path", file])
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.action == "runShortcut" && !entry.undoable)                    // nie da się cofnąć
    }

    @Test func anInlineShellScriptRunsFromAPrivateTemporaryFileThatIsRemoved() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/dane.csv")
        let outcome = try rig.run(shell("echo \"$1\""), on: file)
        #expect(outcome.status == .applied)
        let call = try #require(rig.runner.calls.first)
        #expect(call.executable == "/bin/zsh" && call.arguments.count == 2 && call.arguments[1] == file)
        #expect(call.script == "echo \"$1\"" && call.scriptMode == 0o700)
        #expect(!FileManager.default.fileExists(atPath: call.arguments[0]))         // po wykonaniu nie zostaje nic
        #expect(call.environment["AUTOMATE_FILE"] == file)
        #expect(call.environment["AUTOMATE_FOLDER"] == rig.box.path("in"))
        #expect(call.environment["AUTOMATE_RULE"] == "Moja reguła")
    }

    @Test func aScriptFileIsRunInPlaceWithTheChosenShell() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let script = try rig.box.file("bin/run.sh", "echo ok")
        let file = try rig.box.file("in/a.txt")
        let outcome = try rig.run(.runScript(ScriptAction(language: .shell, shell: "/bin/bash", body: .file(script))), on: file)
        #expect(outcome.status == .applied)
        #expect(rig.runner.calls.first?.executable == "/bin/bash" && rig.runner.calls.first?.arguments == [script, file])
    }

    @Test func aMissingScriptFileFailsWithoutRunningAnything() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let outcome = try rig.run(.runScript(ScriptAction(language: .shell, shell: "/bin/zsh", body: .file(rig.box.path("nie-ma.sh")))), on: file)
        #expect(outcome.status == .failed && outcome.message?.contains("Nie ma pliku skryptu") == true)
        #expect(rig.runner.calls.isEmpty)
    }

    @Test func appleScriptAndJavaScriptUseOsascript() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        _ = try rig.run(.runScript(ScriptAction(language: .appleScript, shell: "/bin/zsh", body: .inline("on run argv\nend run"))), on: file)
        _ = try rig.run(.runScript(ScriptAction(language: .javaScript, shell: "/bin/zsh", body: .inline("function run(argv) {}"))), on: file)
        let apple = rig.runner.calls[0], jxa = rig.runner.calls[1]
        #expect(apple.executable == "/usr/bin/osascript" && apple.arguments.count == 2 && apple.arguments[1] == file && apple.script == "on run argv\nend run")
        #expect(jxa.executable == "/usr/bin/osascript" && Array(jxa.arguments.prefix(2)) == ["-l", "JavaScript"] && jxa.arguments.last == file)
    }

    @Test func theScriptOutputGoesToTheHistoryAndIsCapped() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        rig.runner.result = FileProcessResult(status: 0, output: "  wynik skryptu\n", timedOut: false)
        _ = try rig.run(shell("echo x"), on: file)
        #expect(try rig.history.entries().first?.message == "wynik skryptu")
        rig.runner.result = FileProcessResult(status: 0, output: String(repeating: "z", count: 5000), timedOut: false)
        _ = try rig.run(shell("echo x"), on: file)
        #expect(try rig.history.entries().first?.message?.count ?? 0 <= 2001)
    }

    @Test func aFailingOrHangingScriptIsReportedAndStopsTheRule() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        rig.runner.result = FileProcessResult(status: 3, output: "boom", timedOut: false)
        let failed = try rig.run(shell("exit 3"), on: file)
        #expect(failed.status == .failed && failed.message?.contains("boom") == true && failed.message?.contains("3") == true)
        rig.runner.result = FileProcessResult(status: -1, output: "", timedOut: true)
        let hung = try rig.run(shell("sleep 999"), on: file)
        #expect(hung.status == .failed && hung.message?.contains("limit czasu") == true)
    }

    @Test func aDryRunNeverRunsAScript() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        let outcome = try rig.run(shell("rm -rf /"), on: file, dryRun: true)
        #expect(outcome.status == .previewed && rig.runner.calls.isEmpty)
        #expect(outcome.planned.note?.contains("skrypt") == true)
    }

    @Test func lockedFilesMayStillBeProcessedByScripts() throws {
        // skrypt nie jest akcją „mutującą” w rozumieniu planisty (jak „otwórz”): decyduje o tym treść skryptu, nie plik
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        var reserved = Set<String>()
        let snapshot = FileSnapshot(path: file, isLocked: true)
        let plan = rig.planner.plan(FileRule(name: "R", actions: [.runShortcut(name: "S")]), for: snapshot, now: t0, reserved: &reserved)
        #expect(plan[0].status == .willRun)
    }
}
