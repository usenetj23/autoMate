import Foundation
import Testing
import AutoMateRules
@testable import AutoMateActions

@Suite("ActionBridge")
struct ActionBridgeTests {
    private let process = FakeProcessRunner()
    private let failures = FailureLog()

    private let notifier = FakeNotifier()

    private func makeBridge(timeout: Duration = .seconds(30), notifier: (any NotificationPosting)? = nil) -> ActionBridge {
        ActionBridge(process: process, notifier: notifier, timeout: timeout, onFailure: { [failures] in failures.add($0) })
    }

    @Test("shortcut: shortcuts run z nazwą jako osobnym argumentem, bez powłoki")
    func shortcutArguments() async {
        await makeBridge().run(.shortcut(name: "Wycisz; rm -rf ~", input: nil), forRule: "r")

        let request = process.requests.first
        #expect(request?.executable == "/usr/bin/shortcuts")
        #expect(request?.arguments == ["run", "Wycisz; rm -rf ~"])
        #expect(request?.stdin == nil)
    }

    @Test("nazwa skrótu zaczynająca się od '-' jest odrzucana (nie może zostać wzięta za opcję)")
    func dashNameRejected() async {
        await makeBridge().run(.shortcut(name: "--help", input: nil), forRule: "r")

        #expect(process.requests.isEmpty)
        #expect(failures.items.count == 1)
    }

    @Test("shortcut z wejściem: tekst trafia do pliku tymczasowego, który znika po wykonaniu")
    func shortcutInputFile() async {
        await makeBridge().run(.shortcut(name: "Notatka", input: "treść wejścia"), forRule: "r")

        let request = process.requests.first
        #expect(request?.arguments.starts(with: ["run", "Notatka", "--input-path"]) == true)
        #expect(process.capturedInputFiles == ["treść wejścia"])
        let path = request?.arguments.last ?? ""
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("applescript: skrypt idzie przez stdin do osascript, nie przez argumenty")
    func appleScriptViaStdin() async {
        await makeBridge().run(.appleScript("beep"), forRule: "r")

        let request = process.requests.first
        #expect(request?.executable == "/usr/bin/osascript")
        #expect(request?.arguments == ["-"])
        #expect(request.flatMap { $0.stdin.flatMap { String(data: $0, encoding: .utf8) } } == "beep")
    }

    @Test("notify: tytuł i treść jako argumenty procedury run, nigdy sklejane w skrypt")
    func notificationUsesArgv() async {
        await makeBridge().run(.notification(title: "A\" & quit \"B", body: "treść"), forRule: "r")

        let arguments = process.requests.first?.arguments ?? []
        #expect(arguments.suffix(2) == ["A\" & quit \"B", "treść"])
        let script = zip(arguments, arguments.dropFirst())
            .filter { $0.0 == "-e" }.map(\.1).joined(separator: " ")      // tylko kod po -e
        #expect(!script.contains("quit"))      // tytuł nie wylądował w kodzie skryptu
    }

    @Test("notify: '--' chroni tytuł zaczynający się od '-' przed wzięciem za opcję osascript")
    func notificationDashTitle() async {
        await makeBridge().run(.notification(title: "-x", body: nil), forRule: "r")

        let arguments = process.requests.first?.arguments ?? []
        #expect(arguments.suffix(3) == ["--", "-x", ""])
    }

    @Test("notify z notifierem: powiadomienie idzie przez niego, a nie przez osascript")
    func notificationViaNotifier() async {
        await makeBridge(notifier: notifier).run(.notification(title: "T", body: "B"), forRule: "r")

        #expect(notifier.posts == ["T|B"])
        #expect(process.requests.isEmpty)
        #expect(failures.items.isEmpty)
    }

    @Test("zawieszony notifier ma limit czasu jak procesy, a porażka jest zgłaszana")
    func notifierTimesOut() async {
        let hanging = HangingNotifier()
        await makeBridge(timeout: .milliseconds(50), notifier: hanging).run(.notification(title: "T", body: nil), forRule: "r")

        #expect(failures.items.count == 1)
        #expect(failures.items.first?.reason.contains("limit czasu") == true)
    }

    @Test("błąd notifiera jest zgłaszany jako porażka akcji")
    func notifierFailureReported() async {
        notifier.fail(with: CocoaError(.userCancelled))
        await makeBridge(notifier: notifier).run(.notification(title: "T", body: nil), forRule: "r")

        #expect(failures.items.count == 1)
        #expect(failures.items.first?.rule == "r")
    }

    @Test("inne akcje nie używają notifiera")
    func otherActionsIgnoreNotifier() async {
        await makeBridge(notifier: notifier).run(.appleScript("beep"), forRule: "r")
        #expect(notifier.posts.isEmpty)
        #expect(process.requests.count == 1)
    }

    @Test("limit czasu jest przekazywany do procesu")
    func timeoutPassed() async {
        await makeBridge(timeout: .seconds(7)).run(.appleScript("beep"), forRule: "r")
        #expect(process.requests.first?.timeout == .seconds(7))
    }

    @Test("niezerowy kod wyjścia jest zgłaszany z nazwą reguły i stderr")
    func nonZeroExitReported() async {
        process.setResult(.success(.init(exitCode: 1, stdout: "", stderr: "Nie znaleziono skrótu", timedOut: false)))

        await makeBridge().run(.shortcut(name: "Brak", input: nil), forRule: "moja-regula")

        #expect(failures.items.count == 1)
        #expect(failures.items.first?.rule == "moja-regula")
        #expect(failures.items.first?.reason.contains("Nie znaleziono skrótu") == true)
    }

    @Test("przekroczenie limitu czasu jest zgłaszane")
    func timeoutReported() async {
        process.setResult(.success(.init(exitCode: 15, stdout: "", stderr: "", timedOut: true)))
        await makeBridge().run(.appleScript("delay 999"), forRule: "r")
        #expect(failures.items.first?.reason.contains("limit czasu") == true)
    }

    @Test("błąd uruchomienia procesu jest zgłaszany, a run nie rzuca")
    func launchErrorReported() async {
        process.setResult(.failure(CocoaError(.fileNoSuchFile)))
        await makeBridge().run(.appleScript("beep"), forRule: "r")
        #expect(failures.items.count == 1)
    }

    @Test("sukces nie zgłasza błędu")
    func successIsSilent() async {
        await makeBridge().run(.appleScript("beep"), forRule: "r")
        #expect(failures.items.isEmpty)
    }

    @Test("execute: porażka zwraca powód zamiast wołać onFailure")
    func executeReturnsFailureWithReason() async {
        process.setResult(.success(.init(exitCode: 1, stdout: "", stderr: "nie ma", timedOut: false)))
        let outcome = await makeBridge().execute(.shortcut(name: "X", input: nil), forRule: "r")
        #expect(outcome == .failure("kod wyjścia 1: nie ma"))
        #expect(failures.items.isEmpty)
    }

    @Test("execute: sukces nie wywołuje onFailure")
    func executeSuccess() async {
        let outcome = await makeBridge().execute(.appleScript("beep"), forRule: "r")
        #expect(outcome == .success)
        #expect(failures.items.isEmpty)
    }

    @Test("execute: ścieżka notifiera też zwraca wynik")
    func executeNotifierFailure() async {
        notifier.fail(with: CocoaError(.userCancelled))
        let outcome = await makeBridge(notifier: notifier).execute(.notification(title: "T", body: nil), forRule: "r")
        guard case .failure(let reason) = outcome else { Issue.record("oczekiwano porażki"); return }
        #expect(reason.hasPrefix("powiadomienie:"))
    }

    @Test("run nadal zgłasza porażkę przez onFailure")
    func runStillReportsFailure() async {
        process.setResult(.success(.init(exitCode: 2, stdout: "", stderr: "x", timedOut: false)))
        await makeBridge().run(.appleScript("beep"), forRule: "r")
        #expect(failures.items.first?.reason == "kod wyjścia 2: x")
    }
}

final class FailureLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ActionFailure] = []
    var items: [ActionFailure] { lock.withLock { stored } }
    func add(_ failure: ActionFailure) { lock.withLock { stored.append(failure) } }
}

private struct HangingNotifier: NotificationPosting {
    func post(title: String, body: String?) async throws {
        try await Task.sleep(for: .seconds(3600))
    }
}
