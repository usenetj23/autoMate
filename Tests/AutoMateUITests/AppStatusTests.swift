import AutoMateApp
import Testing

@testable import AutoMateUI

@Suite struct AppStatusTests {
    @Test func symbolPrefersErrorOverPause() {
        #expect(AppStatus().symbolName == "bolt.horizontal.circle")
        #expect(AppStatus(paused: true).symbolName == "pause.circle")
        #expect(AppStatus(paused: true, triggersError: "x").symbolName == "exclamationmark.triangle")
        #expect(AppStatus(configError: "x").symbolName == "exclamationmark.triangle")
    }

    @Test func reportForUncheckedFileKeepsItsError() {
        var status = AppStatus(configError: "stary", triggersError: "stary")
        status.apply(LoadReport(), checkedConfig: false, checkedTriggers: true)
        #expect(status.configError == "stary")
        #expect(status.triggersError == nil)
    }

    @Test func errorsNameTheFile() {
        let status = AppStatus(configError: "a", triggersError: "b")
        #expect(status.errorMessages == ["config.yaml: a", "triggers.yaml: b"])
    }
}
