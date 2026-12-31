import Foundation
import Testing
import AutoMateCore
import AutoMateRules
@testable import AutoMateActions

@Suite("ActionBridge: Intermezzo")
struct IntermezzoActionTests {
    private let process = FakeProcessRunner()
    private let failures = FailureLog()

    private func bridge() -> ActionBridge {
        ActionBridge(process: process, notifier: nil, timeout: .seconds(30), onFailure: { [failures] in failures.add($0) })
    }

    @Test func opensTheAddressInTheBackgroundInIntermezzoOnly() async {
        await bridge().run(.intermezzo(path: "break/long"), forRule: "r")
        let request = process.requests.first
        #expect(request?.executable == "/usr/bin/open")
        #expect(request?.arguments == ["-g", "-b", "com.automit.Intermezzo", "intermezzo://break/long"])
        #expect(failures.items.isEmpty)
    }

    @Test func unknownCommandNeverStartsAProcess() async {
        for bad in ["debug/flag?k=x", "settings", "x y", "postpone/abc"] {
            await bridge().run(.intermezzo(path: bad), forRule: "r")
        }
        #expect(process.requests.isEmpty)
        #expect(failures.items.count == 4)
    }

    @Test func engfCommandRunsItsOwnToolWithTheProfileAsOneArgument() async {
        await bridge().run(.engf(command: "profile/Dom i praca"), forRule: "r")
        #expect(process.requests.first?.executable == EngfCommand.executable)
        #expect(process.requests.first?.arguments == ["profile", "use", "Dom i praca"])
        // eNGF pyta człowieka do 90 s; przerwanie wcześniej liczy jako odmowę i wydłuża przerwę przed następnym pytaniem.
        #expect((process.requests.first?.timeout ?? .zero) > .seconds(90))
        await bridge().run(.engf(command: "pause/1h"), forRule: "r")
        #expect(process.requests.count == 1 && failures.items.count == 1)
    }
}
