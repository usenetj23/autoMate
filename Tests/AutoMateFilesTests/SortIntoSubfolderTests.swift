import Foundation
import Testing
@testable import AutoMateFiles

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let executor: FileActionExecutor
    let planner: FilePlanner

    init() throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        let operations = FSBoxOperations(trashFolder: box.path("kosz"))
        executor = FileActionExecutor(operations: operations, history: history)
        planner = FilePlanner(exists: { operations.exists($0) })
    }

    func run(_ pattern: String, on path: String, reserved: inout Set<String>) throws -> ActionOutcome {
        let rule = FileRule(name: "Sortuj", actions: [.sortIntoSubfolder(FilePattern(pattern))])
        let plan = planner.plan(rule, for: try SystemFileAttributes().read(path: path), now: Date(), reserved: &reserved)
        return executor.execute(plan, rule: rule, folderID: UUID(), dryRun: false)[0]
    }
}

@Suite struct SortIntoSubfolderTests {
    @Test func patternsMustBeRelativeValidSubfolderNames() {
        #expect(FileAction.sortIntoSubfolder(FilePattern("{extension}")).problem == nil)
        #expect(FileAction.sortIntoSubfolder(FilePattern("{year}/{month}")).problem == nil)
        #expect(FileAction.sortIntoSubfolder(FilePattern("Obrazy")).problem == nil)
        for bad in ["", "/abs", "~/x", "a/../b", "{nieznany}", "{niezamkniety"] {
            #expect(FileAction.sortIntoSubfolder(FilePattern(bad)).problem != nil, "\(bad)")
        }
        #expect(FileAction.sortIntoSubfolder(FilePattern("x")).kindName == "sortIntoSubfolder")
    }

    @Test func survivesTheYAML() throws {
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: [.sortIntoSubfolder(FilePattern("{extension}/{year}"))])])])
        #expect(try FileRuleFile.parse(yaml: FileRuleFile.encode(set)) == set)
    }

    @Test func aFileMovesIntoASubfolderNextToItCreatingTheFolder() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/raport.pdf", "A")
        var reserved = Set<String>()
        let outcome = try rig.run("{extension}", on: file, reserved: &reserved)
        #expect(outcome.status == .applied && outcome.planned.destination == rig.box.path("in/pdf/raport.pdf"))
        #expect(rig.box.read("in/pdf/raport.pdf") == "A" && !rig.box.exists("in/raport.pdf"))
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.undoable && entry.action == "sortIntoSubfolder")
    }

    /// Podfolder o nazwie celu na dowolnym poziomie uchodzi za posortowany: „bez zmian” jest bezpieczne, zagnieżdżanie nie.
    @Test func aFileAlreadyInItsSortFolderStaysPutAtAnyDepth() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let sorted = try rig.box.file("in/pdf/a.pdf", "A")
        let elsewhere = try rig.box.file("in/stare/pdf/b.pdf", "B")
        let rule = FileRule(name: "Sortuj", actions: [.sortIntoSubfolder(FilePattern("{extension}"))])
        var reserved = Set<String>()
        let root = rig.box.path("in")
        let first = rig.planner.plan(rule, for: try SystemFileAttributes().read(path: sorted), now: Date(), reserved: &reserved, watchedRoot: root)
        let second = rig.planner.plan(rule, for: try SystemFileAttributes().read(path: elsewhere), now: Date(), reserved: &reserved, watchedRoot: root)
        #expect(first[0].status != .willRun)                                             // już w in/pdf
        #expect(second[0].status != .willRun)                                            // in/stare/pdf: posortowany z in/stare
        let deeper = try rig.box.file("in/Inne/pdf/c.pdf", "C")                            // posortowany w podfolderze głębiej
        let third = rig.planner.plan(rule, for: try SystemFileAttributes().read(path: deeper), now: Date(), reserved: &reserved, watchedRoot: root)
        #expect(third[0].status != .willRun)
        let unsorted = try rig.box.file("in/pdf/stare/d.pdf", "D")                          // „pdf” wyżej, ale tu nieposortowany
        let fourth = rig.planner.plan(rule, for: try SystemFileAttributes().read(path: unsorted), now: Date(), reserved: &reserved, watchedRoot: root)
        #expect(fourth[0].status == .willRun && fourth[0].destination == rig.box.path("in/pdf/stare/pdf/d.pdf"))
    }

    @Test func aCollisionInTheSubfolderGetsANumberAndNothingIsOverwritten() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        try rig.box.file("in/pdf/raport.pdf", "STARY")
        let file = try rig.box.file("in/raport.pdf", "NOWY")
        var reserved = Set<String>()
        _ = try rig.run("{extension}", on: file, reserved: &reserved)
        #expect(rig.box.read("in/pdf/raport.pdf") == "STARY" && rig.box.read("in/pdf/raport 2.pdf") == "NOWY")
    }

    @Test func aFileAlreadyInItsSubfolderIsLeftAloneInsteadOfNestingForever() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/pdf/raport.pdf")
        var reserved = Set<String>()
        let outcome = try rig.run("{extension}", on: file, reserved: &reserved)
        #expect(outcome.status == nil)                                              // „bez zmian”: brak wpisu w historii
        #expect(rig.box.exists("in/pdf/raport.pdf") && !rig.box.exists("in/pdf/pdf"))
    }

    @Test func nestedPatternsCreateEveryLevel() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        var reserved = Set<String>()
        _ = try rig.run("{extension}/dokumenty", on: file, reserved: &reserved)
        #expect(rig.box.exists("in/txt/dokumenty/a.txt"))
    }

    @Test func twoFilesOfOneRunDoNotCollide() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let a = try rig.box.file("in/a/x.pdf", "A"), b = try rig.box.file("in/b/x.pdf", "B")
        var reserved = Set<String>()
        _ = try rig.run("sorted", on: a, reserved: &reserved)
        _ = try rig.run("sorted", on: b, reserved: &reserved)
        #expect(rig.box.read("in/a/sorted/x.pdf") == "A" && rig.box.read("in/b/sorted/x.pdf") == "B")      // każdy w podfolderze własnego folderu
    }
}
