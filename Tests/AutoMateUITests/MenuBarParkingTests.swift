import CoreGraphics
import Testing

@testable import AutoMateUI

@Suite struct MenuBarParkingTests {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let notch = CGRect(x: 650, y: 950, width: 212, height: 32)

    private func parked(
        _ frame: CGRect?, visible: Bool = true, screens: [CGRect]? = nil, notches: [CGRect] = []
    ) -> Bool {
        MenuBarParking.isParked(
            windowFrame: frame, isWindowVisible: visible, screenFrames: screens ?? [screen], notchGaps: notches)
    }

    @Test func itemInItsSlotIsNotParked() {
        #expect(!parked(CGRect(x: 1400, y: 950, width: 30, height: 32)))
    }

    @Test func zeroHeightWindowAtOriginIsParked() {
        // Objaw z żywej sondy: okno przycisku (0, 0, 38, 0).
        #expect(parked(CGRect(x: 0, y: 0, width: 38, height: 0)))
    }

    @Test func missingWindowIsParked() {
        #expect(parked(nil))
    }

    @Test func invisibleWindowIsParked() {
        #expect(parked(CGRect(x: 1400, y: 950, width: 30, height: 32), visible: false))
    }

    @Test func windowOffEveryScreenIsParked() {
        #expect(parked(CGRect(x: -500, y: 950, width: 30, height: 32)))
    }

    @Test func windowOnSecondScreenIsNotParked() {
        let second = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        #expect(!parked(CGRect(x: 2000, y: 1048, width: 30, height: 32), screens: [screen, second]))
    }

    @Test func windowBehindNotchIsParked() {
        #expect(parked(CGRect(x: 700, y: 950, width: 30, height: 32), notches: [notch]))
    }

    @Test func windowBesideNotchIsNotParked() {
        #expect(!parked(CGRect(x: 600, y: 950, width: 30, height: 32), notches: [notch]))
    }

    @Test func modeDecidesWhenChipShows() {
        #expect(StatusChipMode.auto.wantsChip(parked: true))
        #expect(!StatusChipMode.auto.wantsChip(parked: false))
        #expect(StatusChipMode.always.wantsChip(parked: false))
        #expect(!StatusChipMode.never.wantsChip(parked: true))
    }

    @Test func unknownStoredModeFallsBackToAuto() {
        #expect(StatusChipMode(stored: nil) == .auto)
        #expect(StatusChipMode(stored: "bzdura") == .auto)
        #expect(StatusChipMode(stored: "never") == .never)
    }
}
