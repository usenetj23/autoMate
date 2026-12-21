import Foundation
import Testing
@testable import AutoMateFiles

private let folderID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private final class Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func path(_ name: String) -> String { root.appendingPathComponent(name).path }
    @discardableResult
    func file(_ name: String, _ content: String = "treść") throws -> String {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url.path
    }
    func read(_ name: String) -> String? { try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

/// Operacje prawdziwe; Kosz to folder w piaskownicy (test nie może zaśmiecać prawdziwego Kosza).
private final class SandboxOperations: FileOperating, @unchecked Sendable {
    let live = LiveFileOperations()
    let trashFolder: String
    init(trashFolder: String) { self.trashFolder = trashFolder }
    func exists(_ path: String) -> Bool { live.exists(path) }
    func createDirectory(_ path: String) throws { try live.createDirectory(path) }
    func move(_ source: String, to destination: String) throws { try live.move(source, to: destination) }
    func copy(_ source: String, to destination: String) throws { try live.copy(source, to: destination) }
    func trash(_ path: String) throws -> String {
        try live.createDirectory(trashFolder)
        let target = (trashFolder as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        try live.move(path, to: target)
        return target
    }
    func tags(at path: String) -> [String] { live.tags(at: path) }
    func setTags(_ tags: [String], at path: String) throws { try live.setTags(tags, at: path) }
    func colorLabel(at path: String) -> Int { live.colorLabel(at: path) }
    func setColorLabel(_ label: Int, at path: String) throws { try live.setColorLabel(label, at: path) }
    func identity(of path: String) -> FileIdentity? { live.identity(of: path) }
    func isEmptyDirectory(_ path: String) -> Bool { live.isEmptyDirectory(path) }
    func removeEmptyDirectory(_ path: String) throws { try live.removeEmptyDirectory(path) }
}

private struct Rig {
    let box: Sandbox
    let history: FileHistoryStore
    let operations: SandboxOperations
    let executor: FileActionExecutor
    let folders: Folders

    final class Folders: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [WatchedFolder] = []
        var all: [WatchedFolder] {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    init() throws {
        box = try Sandbox()
        history = try FileHistoryStore(path: ":memory:")
        operations = SandboxOperations(trashFolder: box.path("kosz"))
        executor = FileActionExecutor(operations: operations, history: history, now: { t0 })
        folders = Folders()
    }

    var planner: FilePlanner { FilePlanner(exists: { [operations] in operations.exists($0) }, renderer: PatternRenderer(calendar: .current, locale: Locale(identifier: "pl_PL"))) }

    func coordinator() -> UndoCoordinator {
        let folders = self.folders
        return UndoCoordinator(operations: operations, history: history, folders: { folders.all }, now: { t0 })
    }

    @discardableResult
    func run(_ actions: [FileAction], on path: String, batch: UUID = UUID()) throws -> [ActionOutcome] {
        let rule = FileRule(name: "R", actions: actions)
        var reserved = Set<String>()
        let plan = planner.plan(rule, for: try SystemFileAttributes().read(path: path), now: t0, reserved: &reserved)
        return executor.execute(plan, rule: rule, folderID: folderID, batchID: batch, dryRun: false)
    }

    func lastEntry() throws -> HistoryEntry { try #require(try history.entries().first) }
}

@Suite struct UndoMoveTests {
    @Test func undoingAMoveBringsTheSameFileBack() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "ważne")
        let identity = try #require(FileIdentity.of(path: source))
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        let entry = try rig.lastEntry()

        let result = rig.coordinator().undo(entryID: try #require(entry.id))

        #expect(result.status == .undone)
        #expect(rig.box.read("in/a.pdf") == "ważne" && !rig.box.exists("archiwum/a.pdf"))
        #expect(FileIdentity.of(path: source) == identity)
        #expect(try rig.history.entry(id: try #require(entry.id))?.status == .undone)
        #expect(try rig.history.pathRecord(rig.box.path("archiwum/a.pdf")) == nil)
    }

    @Test func undoingARenameRestoresTheOldName() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/stara.txt")
        try rig.run([.rename(pattern: FilePattern("nowa.txt"), conflict: .number)], on: source)
        let result = rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id))
        #expect(result.status == .undone)
        #expect(rig.box.exists("in/stara.txt") && !rig.box.exists("in/nowa.txt"))
    }

    @Test func aFileReplacedAtTheDestinationIsNotTouched() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "ORYGINAŁ")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        let moved = rig.box.path("archiwum/a.pdf")
        try FileManager.default.removeItem(atPath: moved)
        try rig.box.file("archiwum/a.pdf", "COŚ INNEGO")                    // inny plik pod tą samą nazwą

        let result = rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id))

        #expect(result.status == .refused)
        #expect(rig.box.read("archiwum/a.pdf") == "COŚ INNEGO" && !rig.box.exists("in/a.pdf"))
        #expect(try rig.lastEntry().status == .applied && rig.lastEntry().undoable)           // wciąż do cofnięcia
    }

    @Test func aMissingFileIsRefusedNotFailed() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        try FileManager.default.removeItem(atPath: rig.box.path("archiwum/a.pdf"))
        let result = rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id))
        #expect(result.status == .refused)
    }

    @Test func anOccupiedRestorePlaceIsNeverOverwrittenAndTheEntryStaysUndoable() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "PIERWSZY")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        try rig.box.file("in/a.pdf", "NOWY, TA SAMA NAZWA")
        let id = try #require(try rig.lastEntry().id)

        let refused = rig.coordinator().undo(entryID: id)
        #expect(refused.status == .refused)
        #expect(rig.box.read("in/a.pdf") == "NOWY, TA SAMA NAZWA" && rig.box.read("archiwum/a.pdf") == "PIERWSZY")

        try FileManager.default.removeItem(atPath: rig.box.path("in/a.pdf"))
        #expect(rig.coordinator().undo(entryID: id).status == .undone)
        #expect(rig.box.read("in/a.pdf") == "PIERWSZY")
    }

    @Test func aMissingSourceFolderIsRecreated() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        try FileManager.default.removeItem(atPath: rig.box.path("in"))
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(rig.box.exists("in/a.pdf"))
    }

    @Test func entriesThatCannotBeUndoneAreRefused() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf")
        try rig.run([.copy(destination: FilePattern(rig.box.path("kopie")), conflict: .number)], on: source)
        let copyID = try #require(try rig.lastEntry().id)
        #expect(rig.coordinator().undo(entryID: copyID).status == .refused)
        #expect(rig.coordinator().undo(entryID: 9999).status == .refused)                  // nie ma takiego wpisu
        try rig.run([.move(destination: FilePattern(rig.box.path("a")), conflict: .number)], on: source)
        let moveID = try #require(try rig.lastEntry().id)
        #expect(rig.coordinator().undo(entryID: moveID).status == .undone)
        #expect(rig.coordinator().undo(entryID: moveID).status == .refused)                // drugi raz: już cofnięty
    }
}

@Suite struct UndoTrashTests {
    @Test func undoingTrashPutsTheFileBack() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.pdf", "do kosza")
        try rig.run([.trash], on: source)
        #expect(!rig.box.exists("in/a.pdf") && rig.box.exists("kosz/a.pdf"))
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(rig.box.read("in/a.pdf") == "do kosza" && !rig.box.exists("kosz/a.pdf"))
    }
}

@Suite struct UndoTagAndLabelTests {
    @Test func undoingAddTagsRemovesOnlyTheTagsThatActionAdded() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.operations.setTags(["stary"], at: path)
        try rig.run([.addTags(["nowy"])], on: path)
        try rig.operations.setTags(rig.operations.tags(at: path) + ["ręczny"], at: path)     // użytkownik dopisał własny tag

        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(Set(rig.operations.tags(at: path)) == ["stary", "ręczny"])
    }

    @Test func undoingRemoveTagsPutsThemBack() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.operations.setTags(["a", "b"], at: path)
        try rig.run([.removeTags(["a"])], on: path)
        #expect(rig.operations.tags(at: path) == ["b"])
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(Set(rig.operations.tags(at: path)) == ["a", "b"])
    }

    @Test func undoingALabelRestoresThePreviousOne() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.operations.setColorLabel(2, at: path)
        try rig.run([.setColorLabel(ColorLabel(5))], on: path)
        #expect(rig.operations.colorLabel(at: path) == 5)
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(rig.operations.colorLabel(at: path) == 2)
    }

    @Test func aLabelChangedByTheUserSinceIsLeftAlone() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.run([.setColorLabel(ColorLabel(5))], on: path)
        try rig.operations.setColorLabel(3, at: path)                                            // ręczna zmiana po akcji
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .refused)
        #expect(rig.operations.colorLabel(at: path) == 3)
    }

    @Test func tagsAreUndoneOnTheFileEvenAfterItWasMoved() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.run([.addTags(["x"])], on: path)
        let tagEntry = try #require(try rig.lastEntry().id)
        // plik przeniósł się później (inna reguła): pamięć ścieżek zna jego nową ścieżkę
        try rig.history.remember(PathRecord(path: path, folderID: folderID, identity: FileIdentity.of(path: path), lastSeen: t0))
        let moved = rig.box.path("dalej/a.txt")
        try rig.operations.createDirectory(rig.box.path("dalej"))
        try rig.operations.move(path, to: moved)
        _ = try rig.history.movePath(from: path, to: moved)

        #expect(rig.coordinator().undo(entryID: tagEntry).status == .undone)
        #expect(rig.operations.tags(at: moved).isEmpty)
    }

    @Test func aTagEntryOfAFileThatIsGoneIsRefused() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let path = try rig.box.file("in/a.txt")
        try rig.run([.addTags(["x"])], on: path)
        try FileManager.default.removeItem(atPath: path)
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .refused)
    }
}

@Suite struct UndoBatchTests {
    @Test func aBatchIsUndoneNewestFirstAndRestoresEverything() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/raport.pdf", "treść")
        let batch = UUID()
        try rig.run([
            .addTags(["nowy"]), .rename(pattern: FilePattern("2026 raport.pdf"), conflict: .number),
            .move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number),
        ], on: source, batch: batch)
        #expect(rig.box.exists("archiwum/2026 raport.pdf"))

        let results = rig.coordinator().undoBatch(batch)

        #expect(results.map(\.status) == [.undone, .undone, .undone])
        #expect(rig.box.read("in/raport.pdf") == "treść" && !rig.box.exists("archiwum/2026 raport.pdf"))
        #expect(rig.operations.tags(at: source).isEmpty)
        #expect(try rig.history.batch(batch).allSatisfy { $0.status == .undone })
    }

    @Test func whenTheNewestStepCannotBeUndoneTheEarlierOnesDoNotTouchTheWrongFile() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.txt", "A")
        let batch = UUID()
        try rig.run([.rename(pattern: FilePattern("b.txt"), conflict: .number), .move(destination: FilePattern(rig.box.path("dalej")), conflict: .number)], on: source, batch: batch)
        try rig.box.file("in/b.txt", "ZAJĘTE")                              // miejsce po zmianie nazwy zajęte

        let results = rig.coordinator().undoBatch(batch)

        // przeniesienie cofnięte (plik wraca do in/b.txt? nie: zajęte) -> odmowa; zmiana nazwy nie ma czego cofać
        #expect(results.allSatisfy { $0.status == .refused })
        #expect(rig.box.read("in/b.txt") == "ZAJĘTE" && rig.box.read("dalej/b.txt") == "A")
    }

    @Test func previewedAndFailedEntriesAreSkippedInABatch() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/a.txt")
        let batch = UUID()
        try rig.history.append(HistoryEntry(
            timestamp: t0, batchID: batch, folderID: folderID, ruleID: UUID(), ruleName: "R", action: "move", sourcePath: source,
            destinationPath: rig.box.path("x/a.txt"), status: .previewed))
        #expect(rig.coordinator().undoBatch(batch).isEmpty)
    }
}

@Suite struct UndoReprocessingTests {
    private func moveRuleFolder(_ rig: Rig, path: String, matching name: String, previewOnly: Bool = false, enabled: Bool = true, depth: Int = 0) -> WatchedFolder {
        WatchedFolder(
            id: folderID, path: path, enabled: enabled, recursionDepth: depth, previewOnly: previewOnly,
            rules: [FileRule(name: "Wszystko z \(name)", conditions: .leaf(Condition(.name, .contains, .text(name))),
                             actions: [.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)])])
    }

    @Test func undoIsRefusedWhenAnActiveRuleWouldMoveTheFileStraightBack() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/faktura.pdf")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        rig.folders.all = [moveRuleFolder(rig, path: rig.box.path("in"), matching: "faktura")]

        let result = rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id))

        #expect(result.status == .refused && result.message?.contains("Wszystko z faktura") == true)
        #expect(rig.box.exists("archiwum/faktura.pdf") && !rig.box.exists("in/faktura.pdf"))
    }

    @Test func rulesThatWouldNotRunDoNotBlockTheUndo() throws {
        for (preview, enabled, name) in [(true, true, "faktura"), (false, false, "faktura"), (false, true, "umowa")] {
            let rig = try Rig(); defer { rig.box.cleanup() }
            let source = try rig.box.file("in/faktura.pdf")
            try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
            rig.folders.all = [moveRuleFolder(rig, path: rig.box.path("in"), matching: name, previewOnly: preview, enabled: enabled)]
            #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        }
    }

    @Test func aFolderThatDoesNotCoverTheRestorePlaceDoesNotBlock() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/sub/faktura.pdf")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        rig.folders.all = [moveRuleFolder(rig, path: rig.box.path("in"), matching: "faktura", depth: 0)]     // podfolder poza głębokością
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        // z głębokością 1 ten sam przypadek jest odmową
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum2")), conflict: .number)], on: source)
        rig.folders.all = [moveRuleFolder(rig, path: rig.box.path("in"), matching: "faktura", depth: 1)]
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .refused)
    }

    @Test func aRuleThatWouldChangeNothingDoesNotBlock() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/faktura.pdf")
        try rig.run([.move(destination: FilePattern(rig.box.path("archiwum")), conflict: .number)], on: source)
        // reguła tylko ustawia etykietę, którą plik już będzie miał po cofnięciu? plik ma 0, więc to zmiana: kontrola sprawdza tylko ruch
        let folder = WatchedFolder(
            id: folderID, path: rig.box.path("in"), previewOnly: false,
            rules: [FileRule(name: "Ten sam folder", conditions: .leaf(Condition(.name, .contains, .text("faktura"))),
                             actions: [.move(destination: FilePattern(rig.box.path("in")), conflict: .number)])])
        rig.folders.all = [folder]
        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
    }
}

@Suite struct UndoUnarchiveTests {
    @Test func undoingUnarchiveTrashesTheExtractedFolder() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let source = try rig.box.file("in/paczka.zip")
        let extracted = rig.box.path("in/paczka")
        // wynik rozpakowania zapisany tak jak robi to wykonawca (bez uruchamiania bsdtar)
        try FileManager.default.createDirectory(atPath: extracted, withIntermediateDirectories: true)
        try rig.box.file("in/paczka/x.txt")
        try rig.history.append(HistoryEntry(
            timestamp: t0, batchID: UUID(), folderID: folderID, ruleID: UUID(), ruleName: "R", action: "unarchive", sourcePath: source,
            destinationPath: extracted, status: .applied, resultIdentity: FileIdentity.of(path: extracted), undoable: true))

        #expect(rig.coordinator().undo(entryID: try #require(try rig.lastEntry().id)).status == .undone)
        #expect(!rig.box.exists("in/paczka") && rig.box.exists("kosz/paczka") && rig.box.exists("in/paczka.zip"))
    }
}

@Suite struct UnarchiveUndoGuardTests {
    @Test func aFileWrittenAfterExtractionBlocksTheUndo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unpack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("x".utf8).write(to: folder.appendingPathComponent("z-archiwum.txt"))
        #expect(!UndoCoordinator.hasItemsChanged(in: folder.path, after: Date()))
        #expect(UndoCoordinator.hasItemsChanged(in: folder.path, after: Date().addingTimeInterval(-3_600)))   // „rozpakowano” godzinę temu
    }
}
