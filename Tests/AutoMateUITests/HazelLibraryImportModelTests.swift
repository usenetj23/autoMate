import AutoMateFiles
import Testing
@testable import AutoMateUI

@MainActor @Suite struct HazelLibraryImportModelTests {
    private func item(_ name: String, folder: String?, error: String? = nil) -> HazelLibraryFolder {
        HazelLibraryFolder(fileName: name, folderPath: folder, rules: [FileRule(name: "R", actions: [.trash])], needsAttention: 0, error: error)
    }

    private func model(_ items: [HazelLibraryFolder]) async -> HazelLibraryImportModel {
        let m = HazelLibraryImportModel(scanner: { items })
        await m.scan()
        return m
    }

    @Test func aManuallyAssignedFolderBecomesReadyAndCanBeSkipped() async {
        let m = await model([item("a.hazelrules", folder: "/x"), item("b.hazelrules", folder: nil)])
        #expect(m.ready.map(\.fileName) == ["a.hazelrules"] && m.unresolved.map(\.fileName) == ["b.hazelrules"])
        m.assignFolder("/y", to: "b.hazelrules")
        #expect(m.ready.map(\.fileName) == ["a.hazelrules", "b.hazelrules"] && m.unresolved.isEmpty)
        m.setIncluded(false, fileName: "a.hazelrules")
        #expect(m.ready.map(\.fileName) == ["b.hazelrules"] && m.candidates.count == 2)
    }

    @Test func aBrokenFileCannotBeAssigned() async {
        let m = await model([item("c.hazelrules", folder: nil, error: "zły")])
        m.assignFolder("/z", to: "c.hazelrules")
        #expect(m.ready.isEmpty && m.broken.count == 1)
    }
}
