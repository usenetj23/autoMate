import Foundation
import Testing
@testable import AutoMateFiles

private let warsaw: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()
private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { warsaw.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
private let now = at(2026, 11, 6)

private final class Disk: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String>
    init(_ paths: Set<String> = []) { self.paths = paths }
    func exists(_ path: String) -> Bool { lock.withLock { paths.contains(path) } }
}

private func planner(_ existing: Set<String> = []) -> FilePlanner {
    let disk = Disk(existing)
    return FilePlanner(exists: { disk.exists($0) }, renderer: PatternRenderer(calendar: warsaw, locale: Locale(identifier: "pl_PL")))
}

private func plan(_ actions: [FileAction], _ snapshot: FileSnapshot, existing: Set<String> = [], reserved: Set<String> = []) -> [PlannedAction] {
    var reservedPaths = reserved
    return planner(existing).plan(FileRule(name: "R", actions: actions), for: snapshot, now: now, reserved: &reservedPaths)
}

private func file(_ path: String = "/Users/x/Downloads/a.pdf", _ configure: (inout FileSnapshot) -> Void = { _ in }) -> FileSnapshot {
    var snapshot = FileSnapshot(path: path, size: 10, dateAdded: at(2026, 10, 1), dateCreated: at(2026, 10, 1), dateModified: at(2026, 10, 1))
    configure(&snapshot)
    return snapshot
}

@Suite struct MovePlanningTests {
    @Test func movesToTheRenderedFolderKeepingTheFileName() {
        let planned = plan([.move(destination: FilePattern("/Users/x/Archiwum/{added.year}/{added.month}"), conflict: .number)], file())
        #expect(planned.count == 1)
        #expect(planned[0].status == .willRun)
        #expect(planned[0].destination == "/Users/x/Archiwum/2026/10/a.pdf")
        #expect(planned[0].createsFolders)                                                  // folderu jeszcze nie ma
        #expect(plan([.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .number)], file(), existing: ["/Users/x/Archiwum"])[0].createsFolders == false)
    }

    @Test func aCollisionGetsTheNextFreeNumberAndNeverOverwrites() {
        let existing: Set<String> = ["/Users/x/P", "/Users/x/P/a.pdf", "/Users/x/P/a 2.pdf"]
        let planned = plan([.move(destination: FilePattern("/Users/x/P"), conflict: .number)], file(), existing: existing)
        #expect(planned[0].destination == "/Users/x/P/a 3.pdf")
    }

    @Test func skipPolicyLeavesTheFileAloneAndStopsTheRule() {
        let planned = plan([.move(destination: FilePattern("/Users/x/P"), conflict: .skip), .addTags(["x"])], file(), existing: ["/Users/x/P/a.pdf"])
        if case .skipped = planned[0].status {} else { Issue.record("oczekiwano skipped, jest \(planned[0].status)") }
        #expect(planned[1].status == .notReached)                                            // dalsze akcje nie są rozważane
    }

    @Test func movingToTheFolderItIsAlreadyInIsANoChange() {
        let planned = plan([.move(destination: FilePattern("/Users/x/Downloads"), conflict: .number), .addTags(["x"])], file())
        if case .noChange = planned[0].status {} else { Issue.record("oczekiwano noChange") }
        #expect(planned[1].status == .willRun)                                               // no-op nie kończy reguły
    }

    @Test func laterActionsWorkOnTheMovedPath() {
        let planned = plan([
            .move(destination: FilePattern("/Users/x/P"), conflict: .number), .rename(pattern: FilePattern("nowa.pdf"), conflict: .number),
            .setColorLabel(ColorLabel(3)),
        ], file())
        #expect(planned[1].source == "/Users/x/P/a.pdf" && planned[1].destination == "/Users/x/P/nowa.pdf")
        #expect(planned[2].source == "/Users/x/P/nowa.pdf")
    }

    @Test func aFolderCannotGoIntoItself() {
        let folder = file("/Users/x/Downloads/Dane") { $0.isDirectory = true }
        for target in ["/Users/x/Downloads/Dane", "/Users/x/Downloads/Dane/Podfolder"] {
            let planned = plan([.move(destination: FilePattern(target), conflict: .number)], folder)
            if case .blocked = planned[0].status {} else { Issue.record("oczekiwano blocked dla \(target)") }
        }
        #expect(plan([.move(destination: FilePattern("/Users/x/Downloads/Dane2"), conflict: .number)], folder)[0].status == .willRun)   // przedrostek nazwy to nie podfolder
    }

    @Test func twoFilesInOnePassDoNotCollideWithEachOther() {
        var reserved = Set<String>()
        let rule = FileRule(name: "R", actions: [.move(destination: FilePattern("/Users/x/P"), conflict: .number)])
        let first = planner(["/Users/x/P"]).plan(rule, for: file("/Users/x/A/a.pdf"), now: now, reserved: &reserved)
        let second = planner(["/Users/x/P"]).plan(rule, for: file("/Users/x/B/a.pdf"), now: now, reserved: &reserved)
        #expect(first[0].destination == "/Users/x/P/a.pdf" && second[0].destination == "/Users/x/P/a 2.pdf")
    }

    @Test func aMissingDateBlocksTheActionInsteadOfGuessing() {
        let noDate = file { $0.dateAdded = nil }
        let planned = plan([.move(destination: FilePattern("/Users/x/{added.year}"), conflict: .number)], noDate)
        if case .blocked(let message) = planned[0].status { #expect(message.contains("dodania")) } else { Issue.record("oczekiwano blocked") }
    }
}

@Suite struct CopyRenameTrashPlanningTests {
    @Test func copyLeavesTheCurrentPathAlone() {
        let planned = plan([.copy(destination: FilePattern("/Volumes/Kopie"), conflict: .number), .setColorLabel(ColorLabel(2))], file())
        #expect(planned[0].destination == "/Volumes/Kopie/a.pdf")
        #expect(planned[1].source == "/Users/x/Downloads/a.pdf")                            // dalej pracujemy na oryginale
        if case .blocked = plan([.copy(destination: FilePattern("/Users/x/Downloads"), conflict: .number)], file())[0].status {} else { Issue.record("kopia w ten sam folder") }
    }

    @Test func renameUsesThePatternAndSkipsIdenticalNames() {
        let planned = plan([.rename(pattern: FilePattern("{added.year}-{added.month} {name}.{extension}"), conflict: .number)], file())
        #expect(planned[0].destination == "/Users/x/Downloads/2026-10 a.pdf")
        if case .noChange = plan([.rename(pattern: FilePattern("{fileName}"), conflict: .number)], file())[0].status {} else { Issue.record("ta sama nazwa") }
    }

    @Test func renameCollisionIsNumberedOrSkippedPerPolicy() {
        let existing: Set<String> = ["/Users/x/Downloads/b.pdf"]
        #expect(plan([.rename(pattern: FilePattern("b.pdf"), conflict: .number)], file(), existing: existing)[0].destination == "/Users/x/Downloads/b 2.pdf")
        if case .skipped = plan([.rename(pattern: FilePattern("b.pdf"), conflict: .skip)], file(), existing: existing)[0].status {} else { Issue.record("skip") }
    }

    @Test func aCounterTokenFindsTheSmallestFreeNumber() {
        let existing: Set<String> = ["/Users/x/Downloads/foto 1.pdf", "/Users/x/Downloads/foto 2.pdf"]
        let planned = plan([.rename(pattern: FilePattern("foto {counter}.pdf"), conflict: .skip)], file(), existing: existing)
        #expect(planned[0].status == .willRun && planned[0].destination == "/Users/x/Downloads/foto 3.pdf")
    }

    @Test func changingOnlyTheCaseIsNotACollisionWithItself() {
        let existing: Set<String> = ["/Users/x/Downloads/a.pdf"]                              // dysk bez rozróżniania wielkości liter widzi ten sam plik
        let planned = plan([.rename(pattern: FilePattern("A.PDF"), conflict: .skip)], file(), existing: existing)
        #expect(planned[0].status == .willRun && planned[0].destination == "/Users/x/Downloads/A.PDF")
    }

    @Test func aBadNameBlocks() {
        for pattern in ["a/b", "x.", "{yeer}"] {
            if case .blocked = plan([.rename(pattern: FilePattern(pattern), conflict: .number)], file())[0].status {} else { Issue.record("\(pattern)") }
        }
    }

    @Test func trashPlansNoDestinationBecauseTheSystemChoosesIt() {
        let planned = plan([.trash], file())
        #expect(planned[0].status == .willRun && planned[0].destination == nil)
    }
}

@Suite struct TagLabelOpenPlanningTests {
    @Test func tagsAreSimulatedAcrossActionsAndCaseInsensitive() {
        let planned = plan([.addTags(["Faktura", "pilne"]), .addTags(["PILNE"]), .removeTags(["faktura"]), .removeTags(["nie ma"])],
                           file { $0.tags = ["Stary"] })
        #expect(planned[0].status == .willRun && planned[0].note == "Stary, Faktura, pilne")
        if case .noChange = planned[1].status {} else { Issue.record("drugi addTags powinien być bez zmian") }
        #expect(planned[2].status == .willRun && planned[2].note == "Stary, pilne")
        if case .noChange = planned[3].status {} else { Issue.record("brak tagu do usunięcia") }
    }

    @Test func aLabelAlreadySetIsANoChange() {
        if case .noChange = plan([.setColorLabel(ColorLabel(5))], file { $0.colorLabel = 5 })[0].status {} else { Issue.record("etykieta") }
        #expect(plan([.setColorLabel(ColorLabel(5))], file { $0.colorLabel = 0 })[0].status == .willRun)
        #expect(plan([.setColorLabel(ColorLabel(0))], file { $0.colorLabel = 5 })[0].status == .willRun)       // zdjęcie etykiety
    }

    @Test func lockedFilesAreNeverMutatedButCanStillBeCopiedAndOpened() {
        let locked = file { $0.isLocked = true }
        for action in [FileAction.move(destination: FilePattern("/x"), conflict: .number), .rename(pattern: FilePattern("n"), conflict: .number),
                       .trash, .setColorLabel(ColorLabel(1)), .addTags(["a"]), .removeTags(["a"]), .unarchive(destination: nil)] {
            if case .blocked(let message) = plan([action], locked)[0].status { #expect(message.contains("zablokowany")) } else { Issue.record("\(action.kindName)") }
        }
        #expect(plan([.copy(destination: FilePattern("/Volumes/K"), conflict: .number)], locked)[0].status == .willRun)
        #expect(plan([.open(.defaultApp)], locked)[0].status == .willRun)
    }

    @Test func unarchiveNeedsAnArchiveAndPicksAFreeFolderNamedAfterIt() {
        let zip = file("/Users/x/Downloads/projekt.tar.gz") { $0.fileExtension = "gz" }
        let planned = plan([.unarchive(destination: nil)], zip, existing: ["/Users/x/Downloads/projekt"])
        #expect(planned[0].destination == "/Users/x/Downloads/projekt 2")
        let elsewhere = plan([.unarchive(destination: FilePattern("/Users/x/Rozpakowane"))], file("/Users/x/Downloads/a.zip") { $0.contentTypes = ["public.zip-archive", "public.archive"] })
        #expect(elsewhere[0].destination == "/Users/x/Rozpakowane/a" && elsewhere[0].createsFolders)
        if case .blocked = plan([.unarchive(destination: nil)], file())[0].status {} else { Issue.record("pdf to nie archiwum") }
        if case .blocked = plan([.unarchive(destination: nil)], file("/x/Folder.zip") { $0.isDirectory = true })[0].status {} else { Issue.record("folder o nazwie .zip") }
        #expect(FilePlanner.archiveFolderName("a.tar.gz") == "a" && FilePlanner.archiveFolderName("b.zip") == "b" && FilePlanner.archiveFolderName("c.tgz") == "c")
    }

    @Test func aBlockedActionStopsTheRestOfTheRule() {
        let planned = plan([.addTags(["a"]), .rename(pattern: FilePattern("zły/nazwa"), conflict: .number), .trash], file())
        #expect(planned[0].status == .willRun)
        if case .blocked = planned[1].status {} else { Issue.record("blocked") }
        #expect(planned[2].status == .notReached)                                            // Kosz nie wykona się po błędzie w środku
    }
}

@Suite struct HazelSamplePlanningTests {
    @Test func screenshotsAreSortedByYearAndMonth() {
        let planned = plan(HazelSamples.screenshots.actions, file("/Users/x/Downloads/Screenshot 1.png"))
        let home = NSHomeDirectory()
        #expect(planned[0].destination == home + "/Screenshots/2026/10/Screenshot 1.png")
    }

    @Test func textFilesAreRenamedThenMoved() {
        let planned = plan(HazelSamples.textFiles.actions, file("/Users/x/Downloads/mail.txt"))
        #expect(planned[0].destination == "/Users/x/Downloads/2026-10-01 mail.txt")
        #expect(planned[1].source == "/Users/x/Downloads/2026-10-01 mail.txt" && planned[1].destination == NSHomeDirectory() + "/Notatki/Poczta/2026-10-01 mail.txt")
    }

    @Test func theTrashRuleFromTheUsersHazelPlansExactlyOneTrashStep() {
        let planned = plan(HazelSamples.moveToTrash.actions, file())
        #expect(planned.map(\.action) == [.trash] && planned[0].status == .willRun)
    }
}


@Suite struct ConflictPolicyAndOptionsPlanningTests {
    private func planWithDuplicate(_ action: FileAction, existing: Set<String>, duplicate: String? = nil) -> [PlannedAction] {
        var reserved = Set<String>()
        let disk = Disk(existing)
        let planner = FilePlanner(exists: { disk.exists($0) }, renderer: PatternRenderer(calendar: warsaw, locale: Locale(identifier: "pl_PL")),
                                  duplicateOf: { _, _ in duplicate })
        return planner.plan(FileRule(name: "R", actions: [action, .addTags(["po"])]), for: file(), now: now, reserved: &reserved)
    }

    @Test func replaceTrashesTheExistingTargetInsteadOfNumbering() {
        let planned = plan([.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .replace)], file(), existing: ["/Users/x/Archiwum/a.pdf"])
        #expect(planned[0].status == .willRun && planned[0].destination == "/Users/x/Archiwum/a.pdf" && planned[0].replaces == "/Users/x/Archiwum/a.pdf")
    }

    @Test func replaceWithoutAnExistingTargetIsAPlainMove() {
        let planned = plan([.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .replace)], file())
        #expect(planned[0].replaces == nil && planned[0].destination == "/Users/x/Archiwum/a.pdf")
    }

    @Test func throwAwayDiscardsTheNewFileAndStopsTheRule() {
        let planned = plan([.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .throwAway), .addTags(["x"])], file(), existing: ["/Users/x/Archiwum/a.pdf"])
        #expect(planned[0].discardsSource && planned[0].destination == nil)
        if case .notReached = planned[1].status {} else { Issue.record("dalsze akcje nie obejmują wyrzuconego pliku") }
    }

    @Test func aDuplicateIsDiscardedOnlyWhenTheOptionIsOn() {
        let on = planWithDuplicate(.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .number, options: PlacementOptions(throwAwayDuplicate: true)), existing: [], duplicate: "/Users/x/Archiwum/inny.pdf")
        #expect(on[0].discardsSource && on[0].note?.contains("duplikat") == true)
        let off = planWithDuplicate(.move(destination: FilePattern("/Users/x/Archiwum"), conflict: .number), existing: [], duplicate: "/Users/x/Archiwum/inny.pdf")
        #expect(!off[0].discardsSource && off[0].destination == "/Users/x/Archiwum/a.pdf")
    }

    @Test func aCopyNeverSendsTheOriginalToTheTrash() {
        let conflict = plan([.copy(destination: FilePattern("/Users/x/Archiwum"), conflict: .throwAway)], file(), existing: ["/Users/x/Archiwum/a.pdf"])
        #expect(!conflict[0].discardsSource)
        if case .skipped = conflict[0].status {} else { Issue.record("kopia przy kolizji ma być pominięta") }
        let duplicate = planWithDuplicate(.copy(destination: FilePattern("/Users/x/Archiwum"), conflict: .number, options: PlacementOptions(throwAwayDuplicate: true)), existing: [], duplicate: "/Users/x/Archiwum/inny.pdf")
        #expect(!duplicate[0].discardsSource)
        if case .skipped = duplicate[0].status {} else { Issue.record("duplikat przy kopii ma być pominięty") }
    }

    @Test func keepParentFolderAddsTheParentNameToTheTarget() {
        let planned = plan([.copy(destination: FilePattern("/Users/x/Kopie"), conflict: .number, options: PlacementOptions(keepParentFolder: true))], file())
        #expect(planned[0].destination == "/Users/x/Kopie/Downloads/a.pdf" && planned[0].createsFolders)
    }
}

@Suite struct DuplicateFinderAndExecutionTests {
    @Test func theFinderMatchesOnContentNotOnName() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let source = try box.file("in/a.txt", "to samo")
        try box.file("out/inna-nazwa.txt", "to samo")
        try box.file("out/inny-rozmiar.txt", "cos innego")
        #expect(FileDuplicateFinder.find(source, inFolder: box.path("out")) == box.path("out/inna-nazwa.txt"))
        try Data("to samx".utf8).write(to: URL(fileURLWithPath: box.path("out/inna-nazwa.txt")))
        #expect(FileDuplicateFinder.find(source, inFolder: box.path("out")) == nil)
    }

    @Test func replaceSendsTheOldFileToTheTrashAndPlacesTheNewOne() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let source = try box.file("in/a.txt", "nowy")
        try box.file("out/a.txt", "stary")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: ops, history: history)
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [
            FileRule(name: "Zastąp", actions: [.move(destination: FilePattern(box.path("out")), conflict: .replace)])])
        var reserved = Set<String>()
        _ = processor.process(path: source, in: folder, dryRun: false, reserved: &reserved)
        #expect(box.read("out/a.txt") == "nowy" && box.read("kosz/a.txt") == "stary" && !box.exists("in/a.txt"))
    }

    @Test func throwAwayAndDuplicateSendTheNewFileToTheTrash() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let source = try box.file("in/a.txt", "ta sama treść")
        try box.file("out/inna.txt", "ta sama treść")
        let ops = FSBoxOperations(trashFolder: box.path("kosz"))
        let history = try FileHistoryStore(path: ":memory:")
        let processor = FileRuleProcessor(operations: ops, history: history)
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [
            FileRule(name: "Dup", actions: [.move(destination: FilePattern(box.path("out")), conflict: .number, options: PlacementOptions(throwAwayDuplicate: true))])])
        var reserved = Set<String>()
        let result = processor.process(path: source, in: folder, dryRun: false, reserved: &reserved)
        #expect(!box.exists("in/a.txt") && !box.exists("out/a.txt") && box.read("kosz/a.txt") == "ta sama treść" && result.finalPath == nil)
    }
}
