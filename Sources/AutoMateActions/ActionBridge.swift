import Foundation
import os
import AutoMateCore
import AutoMateRules

/// Nieudana akcja: zgłaszana odbiorcy, nigdy nie przerywa silnika reguł.
public struct ActionFailure: Sendable, Equatable {
    public let rule: String
    public let action: ActionSpec
    public let reason: String

    public init(rule: String, action: ActionSpec, reason: String) {
        self.rule = rule
        self.action = action
        self.reason = reason
    }
}

/// Wykonuje akcje reguł procesami systemowymi, zawsze bez powłoki:
/// - `shortcut` → `shortcuts run <nazwa> [--input-path <plik tymczasowy>]`
/// - `appleScript` → `osascript -` (skrypt przez stdin)
/// - `notification` → `NotificationPosting` (z pakietu `.app`), a bez niego `osascript` z treścią jako
///   argumenty procedury `run`, nigdy sklejoną ze skryptem (macOS może je wtedy po cichu odrzucić).
///
/// Stan systemu nie jest interpolowany do skryptów: akcje zawierają wyłącznie to, co napisano w regule.
/// `osascript` i `shortcuts` wymagają zgody Automation (TCC) dla procesu aplikacji.
public struct ActionBridge: ActionRunning, ActionExecuting {
    private static let logger = Logger(subsystem: "pl.automate", category: "actions")

    private let process: any ProcessRunning
    private let notifier: (any NotificationPosting)?
    private let timeout: Duration
    private let onFailure: @Sendable (ActionFailure) -> Void
    private let speechDevice: @Sendable (String) -> UInt32?

    public init(
        process: any ProcessRunning = SystemProcessRunner(),
        notifier: (any NotificationPosting)? = nil,
        timeout: Duration = .seconds(30),
        onFailure: (@Sendable (ActionFailure) -> Void)? = nil,
        speechDevice: @escaping @Sendable (String) -> UInt32? = SystemAudioOutputs.deviceID(forUID:)
    ) {
        self.speechDevice = speechDevice
        self.process = process
        self.notifier = notifier
        self.timeout = timeout
        self.onFailure = onFailure ?? { failure in
            Self.logger.error("Akcja reguły '\(failure.rule, privacy: .public)' nie powiodła się: \(failure.reason, privacy: .public)")
        }
    }

    public func run(_ action: ActionSpec, forRule rule: String) async {
        if case .failure(let reason)? = await perform(action, forRule: rule) {
            fail(rule, action, reason)
        }
    }

    public func execute(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome {
        await perform(action, forRule: rule) ?? .failure("anulowano")
    }

    /// Wspólna logika; `nil` oznacza anulowanie (zatrzymanie demona), które nie jest porażką akcji.
    private func perform(_ action: ActionSpec, forRule rule: String) async -> ActionOutcome? {
        if case .notification(let title, let body) = action, let notifier {
            do {
                try await Self.withTimeout(timeout) { try await notifier.post(title: title, body: body) }
                return .success
            } catch is TimedOut {
                return .failure(L("przekroczono limit czasu (\(String(describing: timeout)))"))
            } catch is CancellationError {
                return nil
            } catch {
                return .failure("powiadomienie: \(error)")
            }
        }
        // Pusty tekst (np. wiadomość bez treści) nie jest błędem: po prostu nie ma co mówić.
        if case .speak(let text, _, _) = action, SpeechText.prepare(text) == nil { return .success }
        var tempFile: String?
        defer { if let tempFile { try? FileManager.default.removeItem(atPath: tempFile) } }
        do {
            let request = try request(for: action, tempFile: &tempFile)
            let result = try await process.run(request)
            if result.timedOut {
                return .failure(L("przekroczono limit czasu (\(String(describing: timeout)))"))
            } else if result.exitCode != 0 {
                let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(L("kod wyjścia \(result.exitCode)") + (detail.isEmpty ? "" : ": \(detail)"))
            }
            return .success
        } catch let error as BridgeError {
            return .failure(error.message)
        } catch {
            return .failure(L("nie udało się uruchomić procesu: \(error.localizedDescription)"))
        }
    }

    // MARK: -

    private struct BridgeError: Error { let message: String }
    private struct TimedOut: Error {}

    /// Ścieżka `notifier` nie przechodzi przez `ProcessRunning`, więc potrzebuje własnego limitu:
    /// zawieszone żądanie zgody blokowałoby cały łańcuch akcji reguły.
    private static func withTimeout(_ limit: Duration, _ work: @escaping @Sendable () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw TimedOut()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func fail(_ rule: String, _ action: ActionSpec, _ reason: String) {
        onFailure(ActionFailure(rule: rule, action: action, reason: reason))
    }

    private func request(for action: ActionSpec, tempFile: inout String?) throws -> ProcessRequest {
        switch action {
        case .shortcut(let name, let input):
            guard !name.hasPrefix("-") else {
                throw BridgeError(message: L("nazwa skrótu nie może zaczynać się od '-'"))
            }
            var arguments = ["run", name]
            if let input {
                let path = try writeInput(input)
                tempFile = path
                arguments += ["--input-path", path]
            }
            return ProcessRequest(executable: "/usr/bin/shortcuts", arguments: arguments, timeout: timeout)
        case .appleScript(let source):
            return ProcessRequest(
                executable: "/usr/bin/osascript", arguments: ["-"], stdin: Data(source.utf8), timeout: timeout)
        case .intermezzo(let path):
            guard let url = IntermezzoCommand.url(for: path) else {
                throw BridgeError(message: L("nieznane polecenie Intermezzo „\(path)”"))
            }
            // `-g`: bez wysuwania aplikacji na wierzch; `-b`: adres trafia do Intermezzo, a nie do innej aplikacji.
            return ProcessRequest(
                executable: "/usr/bin/open", arguments: ["-g", "-b", IntermezzoCommand.bundleIdentifier, url], timeout: timeout)
        case .engf(let command):
            guard let arguments = EngfCommand.arguments(for: command) else {
                throw BridgeError(message: L("nieznane polecenie eNGF „\(command)”"))
            }
            // Polecenie, które osłabia ochronę, czeka na odpowiedź w oknie eNGF. Przerwane wcześniej liczy się tam jako odmowa.
            return ProcessRequest(executable: EngfCommand.executable, arguments: arguments, timeout: max(timeout, EngfCommand.answerLimit))
        case .speak(let text, let voice, let deviceUID):
            guard let prepared = SpeechText.prepare(text) else { throw BridgeError(message: L("brak tekstu do przeczytania")) }
            var arguments: [String] = []
            if let voice, !voice.isEmpty {
                guard !voice.hasPrefix("-") else { throw BridgeError(message: L("nazwa głosu nie może zaczynać się od '-'")) }
                arguments += ["-v", voice]
            }
            if let deviceUID, !deviceUID.isEmpty {
                // Wybrane wyjście jest nieobecne (słuchawki rozłączone): nie mówimy nic, żeby nie czytać prywatnej treści na głośnikach.
                guard let device = speechDevice(deviceUID) else { throw BridgeError(message: L("wyjście audio niedostępne, nie czytam na głos")) }
                arguments += ["-a", String(device)]
            }
            return ProcessRequest(executable: "/usr/bin/say", arguments: arguments + ["--", prepared], timeout: max(timeout, .seconds(60)))
        case .notification(let title, let body):
            return ProcessRequest(
                executable: "/usr/bin/osascript",
                arguments: [
                    "-e", "on run argv",
                    "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                    "-e", "end run",
                    "--",                          // dalsze argumenty to dane, nie opcje
                    title, body ?? "",
                ],
                timeout: timeout)
        }
    }

    private func writeInput(_ text: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automate-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
        else { throw BridgeError(message: L("nie udało się zapisać wejścia skrótu")) }
        return url.path
    }
}
