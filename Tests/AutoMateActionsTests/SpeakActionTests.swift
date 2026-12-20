import Foundation
import Testing
import AutoMateRules
@testable import AutoMateActions

@Suite("Akcja speak")
struct SpeakActionTests {
    private let process = FakeProcessRunner()
    private let failures = FailureLog()

    private func bridge(devices: [String: UInt32] = [:]) -> ActionBridge {
        ActionBridge(process: process, onFailure: { [failures] in failures.add($0) }, speechDevice: { devices[$0] })
    }

    @Test("say dostaje tekst jako osobny argument po „--”, bez powłoki")
    func plainArguments() async {
        await bridge().run(.speak(text: "Cześć; rm -rf ~", voice: nil, deviceUID: nil), forRule: "r")
        let request = process.requests.first
        #expect(request?.executable == "/usr/bin/say")
        #expect(request?.arguments == ["--", "Cześć; rm -rf ~"])
    }

    @Test("tekst zaczynający się od „-” nie może zostać wzięty za opcję")
    func leadingDashIsData() async {
        await bridge().run(.speak(text: "-v Zosia", voice: nil, deviceUID: nil), forRule: "r")
        #expect(process.requests.first?.arguments == ["--", "-v Zosia"])
    }

    @Test("głos i urządzenie wyjścia: -v oraz -a z identyfikatorem urządzenia")
    func voiceAndDevice() async {
        await bridge(devices: ["uid-airpods": 73]).run(.speak(text: "Hej", voice: "Zosia", deviceUID: "uid-airpods"), forRule: "r")
        #expect(process.requests.first?.arguments == ["-v", "Zosia", "-a", "73", "--", "Hej"])
    }

    @Test("wybrane urządzenie jest niedostępne: nic nie jest mówione (np. nie na głośnikach zamiast na słuchawkach)")
    func missingDeviceMeansSilence() async {
        let outcome = await bridge().execute(.speak(text: "Tajne", voice: nil, deviceUID: "uid-nie-ma"), forRule: "r")
        #expect(process.requests.isEmpty)
        if case .failure(let reason) = outcome { #expect(reason.contains("wyjści")) } else { Issue.record("oczekiwano porażki") }
    }

    @Test("nazwa głosu zaczynająca się od „-” jest odrzucana")
    func dashVoiceRejected() async {
        let outcome = await bridge().execute(.speak(text: "Hej", voice: "--help", deviceUID: nil), forRule: "r")
        #expect(process.requests.isEmpty)
        if case .failure = outcome {} else { Issue.record("oczekiwano porażki") }
    }

    @Test("pusty tekst nic nie mówi i nie jest błędem")
    func emptyTextIsANoOp() async {
        let outcome = await bridge().execute(.speak(text: " \n ", voice: nil, deviceUID: nil), forRule: "r")
        #expect(process.requests.isEmpty)
        #expect(outcome == .success)
    }
}

@Suite("SpeechText")
struct SpeechTextTests {
    @Test("polecenia osadzone w mowie ([[volm 0.1]] itd.) są neutralizowane")
    func embeddedCommandsAreDefused() {
        let prepared = SpeechText.prepare("Hej [[volm 0.0]] ty [[rate 900]]")
        #expect(prepared?.contains("[[") == false)
        #expect(prepared?.contains("Hej") == true && prepared?.contains("ty") == true)
    }

    @Test("znaki sterujące i nowe linie zamieniają się w odstępy, a tekst jest przycinany")
    func whitespaceIsNormalised() {
        #expect(SpeechText.prepare("  a\n\nb\tc\u{07}d  ") == "a b c d")
        #expect(SpeechText.prepare("\u{0}\u{1}") == nil)
    }

    @Test("długi tekst jest skracany do limitu z wielokropkiem")
    func longTextIsTruncated() {
        let long = String(repeating: "słowo ", count: 200)
        let prepared = SpeechText.prepare(long)
        #expect((prepared?.count ?? 0) <= SpeechText.maxLength + 1)
        #expect(prepared?.hasSuffix("…") == true)
        #expect(SpeechText.prepare("krótki") == "krótki")
    }
}

@Suite("SpeechVoiceList")
struct SpeechVoiceListTests {
    @Test("wiersze `say -v ?`: nazwa (także z nawiasami i spacjami), język i próbka po „#”")
    func parsesVoiceLines() {
        let output = """
        Zosia               pl_PL    # Cześć! Nazywam się Zosia.
        Eddy (angielski (USA)) en_US    # Hello! My name is Eddy.
        Grandma (niemiecki (Niemcy)) de_DE    # Hallo!
        śmieci bez języka
        """
        let voices = SpeechVoiceList.parse(output)
        #expect(voices.map(\.name) == ["Zosia", "Eddy (angielski (USA))", "Grandma (niemiecki (Niemcy))"])
        #expect(voices.map(\.language) == ["pl_PL", "en_US", "de_DE"])
    }

    @Test("polskie głosy są na początku listy, reszta alfabetycznie")
    func polishVoicesFirst() {
        let voices = SpeechVoiceList.parse("""
        Alex en_US    # x
        Zosia pl_PL    # x
        Agnieszka pl_PL    # x
        """)
        #expect(SpeechVoiceList.sorted(voices).map(\.name) == ["Agnieszka", "Zosia", "Alex"])
    }
}
