import Foundation
import Testing
@testable import AutoMateUI

@Suite struct UpdateModeTests {
    @Test func modeFollowsSparkleSwitches() {
        #expect(UpdateMode(checks: false, downloads: false) == .off)
        #expect(UpdateMode(checks: false, downloads: true) == .off)          // downloads without checks never happen
        #expect(UpdateMode(checks: true, downloads: false) == .notify)
        #expect(UpdateMode(checks: true, downloads: true) == .install)
    }

    @Test func everyModeRoundTripsThroughTheSwitches() {
        for mode in UpdateMode.allCases {
            #expect(UpdateMode(checks: mode.checksAutomatically, downloads: mode.downloadsAutomatically) == mode)
        }
    }
}

@Suite struct UpdateFeedTests {
    @Test func onlyA32ByteBase64KeyCountsAsConfigured() {
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        #expect(UpdateFeed.isConfigured(publicKey: key))
        #expect(UpdateFeed.isConfigured(publicKey: " \(key)\n"))
        #expect(!UpdateFeed.isConfigured(publicKey: nil))
        #expect(!UpdateFeed.isConfigured(publicKey: ""))
        #expect(!UpdateFeed.isConfigured(publicKey: "not base64"))
        #expect(!UpdateFeed.isConfigured(publicKey: Data(repeating: 7, count: 31).base64EncodedString()))
    }

    @Test func feedIsTheLatestReleaseOfThePublicRepository() {
        #expect(UpdateFeed.url.absoluteString == "https://github.com/usenetj23/autoMate/releases/latest/download/appcast.xml")
    }
}

@MainActor @Suite struct UpdatesModelTests {
    @Test func controlsCallTheUpdaterAndCheckingClearsTheOffer() {
        let model = UpdatesModel()
        var modes: [UpdateMode] = [], checks = 0
        model.onSetMode = { modes.append($0) }
        model.onCheckNow = { checks += 1 }
        model.pendingVersion = "0.2.0"
        model.setMode(.install)
        model.checkNow()
        #expect(modes == [.install] && checks == 1 && model.pendingVersion == nil)
    }
}
