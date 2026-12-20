import Testing

@testable import AutoMateUI

@Suite struct SurfaceTintTests {
    @Test func parsesHexWithAndWithoutHash() {
        #expect(SurfaceTint.rgb(fromHex: "FF8000") == RGB(red: 1, green: 128.0 / 255, blue: 0))
        #expect(SurfaceTint.rgb(fromHex: " #1C2638 ") == SurfaceTint.rgb(fromHex: "1C2638"))
    }

    @Test func rejectsMalformedHex() {
        for bad in ["", "FFF", "GGGGGG", "1234567", "#12"] { #expect(SurfaceTint.rgb(fromHex: bad) == nil) }
    }

    @Test func unsetOrBrokenTintFallsBackToTheDefaultNavy() {
        let navy = SurfaceTint.rgb(fromHex: SurfaceTint.defaultHex)
        #expect(SurfaceTint.resolved(hex: nil) == navy)
        #expect(SurfaceTint.resolved(hex: "zły") == navy)
    }

    @Test func gradientBottomIsTheSameHueMuchDarker() {
        let g = SurfaceTint.gradient(hex: "804020")
        #expect(g.top == SurfaceTint.rgb(fromHex: "804020"))
        #expect(abs(g.bottom.red - g.top.red * 0.45) < 1e-9)
        #expect(abs(g.bottom.blue - g.top.blue * 0.45) < 1e-9)
    }

    @Test func hexRoundTripsAndClamps() {
        #expect(SurfaceTint.hex(red: 1, green: 0, blue: 0.5) == "FF0080")
        #expect(SurfaceTint.hex(red: 2, green: -1, blue: 0) == "FF0000")
        let c = SurfaceTint.resolved(hex: "1C2638")
        #expect(SurfaceTint.hex(red: c.red, green: c.green, blue: c.blue) == "1C2638")
    }

    @Test func storedThemeFallsBackToNavy() {
        #expect(SurfaceTheme(stored: nil) == .navy)
        #expect(SurfaceTheme(stored: "bzdura") == .navy)
        #expect(SurfaceTheme(stored: "holo") == .holo)
    }
}
