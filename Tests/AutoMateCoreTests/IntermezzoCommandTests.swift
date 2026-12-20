import Testing
@testable import AutoMateCore

@Suite struct IntermezzoCommandTests {
    @Test func everyCatalogPathNormalisesOnceTimesAreFilled() {
        for entry in IntermezzoCommand.entries {
            let path = entry.path.replacingOccurrences(of: "<czas>", with: "10m")
            #expect(IntermezzoCommand.normalize(path) == path, "\(entry.path)")
            #expect(IntermezzoCommand.url(for: path) == "intermezzo://\(path)")
        }
    }

    @Test func timesFollowIntermezzosGrammar() {
        for good in ["5", "90s", "10m", "2h", "1d", "9999"] { #expect(IntermezzoCommand.normalize("postpone/\(good)") != nil, "\(good)") }
        for bad in ["", "m", "10x", "10 m", "-5", "1.5m", "12345", "٣m", "10mm"] { #expect(IntermezzoCommand.normalize("postpone/\(bad)") == nil, "\(bad)") }
        #expect(IntermezzoCommand.normalize("postpone") == nil)                  // czas wymagany w tym wpisie katalogu
    }

    @Test func onlyTheCatalogIsAccepted() {
        for bad in ["debug/flag", "settings/workLog", "button/Water", "break", "break/short/postpone/2m", "light/pause",
                    "awake", "../etc", "break/short?x=1", "break//short", "/break/short", "INTERMEZZO://break/short", "skip/now", ""] {
            #expect(IntermezzoCommand.normalize(bad) == nil, "\(bad)")
            #expect(IntermezzoCommand.url(for: bad) == nil, "\(bad)")
        }
        #expect(IntermezzoCommand.normalize("  skip ") == "skip")
        #expect(IntermezzoCommand.normalize("notify") == "notify")
    }

    @Test func catalogHasUniquePathsAndTitles() {
        #expect(Set(IntermezzoCommand.entries.map(\.path)).count == IntermezzoCommand.entries.count)
        #expect(IntermezzoCommand.entries.allSatisfy { !$0.title.isEmpty })
        #expect(IntermezzoCommand.entries.filter(\.takesTime).count == 3)
    }
}
