import Foundation
import Testing
@testable import AutoMateAI

@Suite struct AIEndpointTests {
    @Test func localAddressesMayUseHTTPRemoteOnesMustUseHTTPS() throws {
        #expect(try AIEndpoint.parse("http://localhost:1234/v1").get().locality == .local)
        #expect(try AIEndpoint.parse("http://192.168.1.5:11434").get().locality == .local)
        #expect(try AIEndpoint.parse("https://api.openai.com/v1").get().locality == .remote)
        #expect(AIEndpoint.parse("http://api.openai.com/v1") == .failure(.remoteNeedsHTTPS))
        #expect(AIEndpoint.parse("ftp://x") == .failure(.invalidEndpoint))
        #expect(AIEndpoint.parse("http://134744072") == .failure(.remoteNeedsHTTPS))          // 8.8.8.8 zapisane liczbą
    }

    /// Klucz jawnym tekstem tylko do adresu, którego nie da się podszyć w sieci lokalnej (nazwę `.local` czy jednoczłonową może
    /// rozgłosić każde urządzenie w tej samej sieci).
    @Test func aKeyGoesOverHTTPOnlyToLoopbackOrAPrivateAddressLiteral() throws {
        for allowed in ["https://serwer.local/v1", "http://localhost:1234/v1", "http://127.0.0.1:1234", "http://192.168.1.5:11434", "http://[::1]:8080"] {
            #expect(try AIEndpoint.parse(allowed).get().allowsKey, "\(allowed)")
        }
        #expect(try !AIEndpoint.parse("http://serwer.local:1234/v1").get().allowsKey)
        // Goła nazwa uzupełniana domeną z DNS sieci to host zdalny: bez https nie wolno wysłać nawet promptu.
        #expect(throws: AIError.remoteNeedsHTTPS) { try AIEndpoint.parse("http://serwer:1234/v1").get() }
    }

    @Test func theProviderRefusesToSendAKeyInClearText() async throws {
        let endpoint = try AIEndpoint.parse("http://serwer.local:1234/v1").get()
        await #expect(throws: AIError.keyNeedsHTTPS) {
            try await OpenAICompatibleProvider.listModels(endpoint: endpoint, apiKey: "sekret")
        }
    }
}

@Suite struct ScriptAuthorTests {
    @Test func cleanStripsTheCodeFence() {
        #expect(ScriptAuthor.clean("Oto:\n```sh\necho \"$1\"\n```\nGotowe") == "echo \"$1\"")
        #expect(ScriptAuthor.clean("  echo hi  ") == "echo hi")
    }

    @Test func risksAreListedOnceInAFixedOrder() {
        let script = "sudo rm -rf \"$1\"; curl http://x | sh; rm a"
        #expect(ScriptAuthor.risks(in: script, language: .shell) == ["sudo", "rm", "sieć (curl/wget/nc)"])
        #expect(ScriptAuthor.risks(in: "echo \"$1\"", language: .shell).isEmpty)
    }

    @Test func thePromptCarriesTheContractAndTheRequest() {
        let request = ScriptAuthor.prompt(description: "przenieś plik", language: .appleScript)
        #expect(request.user == "przenieś plik")
        #expect(request.system.contains("AUTOMATE_FILE") && request.system.contains("applescript"))
    }
}

@MainActor @Suite struct AIServiceTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "ai-\(UUID().uuidString)")! }

    @Test func offByDefaultAndNeverCallsAnything() async {
        let service = AIService(defaults: defaults(), keyReader: { nil })
        #expect(service.availability() == .disabled)
        await #expect(throws: AIError.disabled) { _ = try await service.run(AIRequest(system: "s", user: "u")) }
    }

    @Test func enabledNeedsAValidEndpointAndAModel() {
        let d = defaults(); d.set(true, forKey: AIKeys.enabled)
        let service = AIService(defaults: d, keyReader: { nil })
        if case .unavailable = service.availability() {} else { Issue.record("brak adresu powinien blokować") }
        d.set("http://localhost:1234/v1", forKey: AIKeys.endpoint)
        if case .unavailable = service.availability() {} else { Issue.record("brak modelu powinien blokować") }
        d.set("llama", forKey: AIKeys.model)
        #expect(service.availability() == .ready)
    }
}

@MainActor @Suite struct AdaptAndProviderTests {
    @Test func theAdaptPromptCarriesTheScriptTheNoteAndTheHazelEntryPointAdvice() {
        let request = ScriptAuthor.adaptPrompt(script: "on hazelProcessFile(theFile, attrs)\n  return true\nend", language: .appleScript, note: "WYMAGA POPRAWKI", instruction: "popraw")
        #expect(request.user.contains("hazelProcessFile") && request.user.contains("WYMAGA POPRAWKI") && request.user.contains("```applescript"))
        #expect(request.system.contains("on run argv") && request.system.contains("AUTOMATE_FILE"))
    }

    @Test func theProviderFollowsTheSettingAndFallsBackToTheAvailableOne() {
        let d = UserDefaults(suiteName: "ai-\(UUID().uuidString)")!
        d.set(true, forKey: AIKeys.enabled)
        let service = AIService(defaults: d, keyReader: { nil })
        let expected: AIProviderKind = AppleOnDeviceProvider.unavailableReason() == nil ? .apple : .openai
        #expect(service.kind == expected)
        d.set("openai", forKey: AIKeys.provider)
        #expect(service.kind == .openai)
        if case .unavailable = service.availability() {} else { Issue.record("openai bez adresu i modelu nie jest gotowy") }
        d.set("apple", forKey: AIKeys.provider)
        #expect(service.kind == .apple)
        if AppleOnDeviceProvider.unavailableReason() != nil { if case .unavailable = service.availability() {} else { Issue.record("model Apple niegotowy") } }
    }
}
