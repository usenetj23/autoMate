import Foundation
import Testing
@testable import AutoMateFiles

/// Planer nigdy nie wyrzuca do Kosza ani nie zastępuje pliku, który właśnie przenosi, ani folderu, w którym ten plik leży.
/// Testy na prawdziwych plikach, bo chodzi o tożsamość (urządzenie + i-węzeł), a nie o pisownię ścieżki.
@Suite struct PlannerSafetyTests {
    private let operations = LiveFileOperations()

    private func plan(_ action: FileAction, _ path: String, watchedRoot: String? = nil) throws -> PlannedAction {
        let snapshot = try SystemFileAttributes().read(path: path)
        var reserved = Set<String>()
        let planner = FilePlanner(exists: { [operations] in operations.exists($0) })
        return planner.plan(FileRule(name: "R", actions: [action]), for: snapshot, now: Date(), reserved: &reserved, watchedRoot: watchedRoot)[0]
    }

    private func isHarmless(_ planned: PlannedAction) -> Bool {
        switch planned.status {
        case .noChange, .blocked, .skipped: true
        default: !planned.discardsSource && planned.replaces == nil
        }
    }

    @Test(arguments: [ConflictPolicy.throwAway, .replace, .number])
    func keepingTheParentFolderWhenTheFileIsAlreadyThereChangesNothing(conflict: ConflictPolicy) throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("D/sub/x.txt")
        let planned = try plan(.move(destination: FilePattern(box.path("D")), conflict: conflict,
                                     options: PlacementOptions(keepParentFolder: true)), file)
        guard case .noChange = planned.status else { Issue.record("oczekiwano „bez zmian”, jest \(planned.status)"); return }
    }

    @Test(arguments: [ConflictPolicy.throwAway, .replace])
    func aDestinationSpelledWithADifferentCaseIsTheSameFile(conflict: ConflictPolicy) throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("Pobrane/PDF/x.pdf")
        let planned = try plan(.move(destination: FilePattern(box.path("pobrane/pdf")), conflict: conflict), file)
        #expect(isHarmless(planned), "plan: \(planned.status), replaces: \(String(describing: planned.replaces)), discards: \(planned.discardsSource)")
    }

    @Test func replaceNeverTargetsAFolderThatContainsTheFile() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("D/foo/foo")
        try box.file("D/foo/inny.txt")
        let planned = try plan(.move(destination: FilePattern(box.path("D")), conflict: .replace), file)
        #expect(planned.replaces == nil && isHarmless(planned), "plan: \(planned.status), replaces: \(String(describing: planned.replaces))")
    }

    @Test func aCopyIntoTheSameFolderSpelledDifferentlyIsBlocked() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("Pobrane/x.txt")
        let planned = try plan(.copy(destination: FilePattern(box.path("pobrane")), conflict: .replace), file)
        #expect(isHarmless(planned) && planned.replaces == nil)
    }

    @Test func theDuplicateFinderNeverReportsTheSourceItselfUnderAnotherSpelling() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let file = try box.file("Pobrane/x.txt", "ta sama treść")
        #expect(FileDuplicateFinder.find(file, inFolder: box.path("pobrane")) == nil)
        let other = try box.file("Pobrane/y.txt", "ta sama treść")
        #expect(FileDuplicateFinder.find(file, inFolder: box.path("pobrane"))?.hasSuffix("/y.txt") == true)
        _ = other
    }
}

@Suite struct DestinationSafetyCaseTests {
    @Test func protectedPlacesIgnoreLetterCaseAndSymlinks() throws {
        #expect(DestinationSafety.isProtected("~/library/launchagents"))
        #expect(DestinationSafety.isProtected("/LIBRARY/LaunchDaemons/x"))
        #expect(!DestinationSafety.isProtected("~/library/cloudstorage/OneDrive/Faktury"))
        let box = FileManager.default.temporaryDirectory.appendingPathComponent("dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        let link = box.appendingPathComponent("skrot").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: NSHomeDirectory() + "/Library")
        #expect(DestinationSafety.isProtected(link + "/LaunchAgents/nowy"))
    }
}
