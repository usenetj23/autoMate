import AutoMateFiles
import AutoMateSources
import Foundation
import Testing

@testable import AutoMateApp

private final class Box {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("filescmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("in"), withIntermediateDirectories: true)
    }
    var rules: URL { dir.appendingPathComponent("file-rules.yaml") }
    var history: URL { dir.appendingPathComponent("hist/file-history.sqlite") }
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
    @discardableResult func file(_ name: String) throws -> String {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url.path
    }
    func write(_ folders: [WatchedFolder]) throws { try FileRuleStore(url: rules).save(FileRuleSet(folders: folders)) }
    func folder(preview: Bool = true, enabled: Bool = true, path: String? = nil, id: UUID = UUID()) -> WatchedFolder {
        WatchedFolder(
            id: id, path: path ?? self.path("in"), enabled: enabled, previewOnly: preview,
            rules: [FileRule(name: "Do archiwum", conditions: .always, actions: [.move(destination: FilePattern(self.path("archiwum")), conflict: .number)])])
    }
    func run(_ mode: FilesCommandMode, listing: any VolumeListing = NoVolumes()) -> FilesCommandOutput {
        FilesCommand.execute(mode, rulesURL: rules, historyURL: history, listing: listing)
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private struct NoVolumes: VolumeListing { func mountedVolumes() -> [MountedVolume] { [] } }

@Suite struct FilesCommandTests {
    @Test func validateCountsFoldersAndRules() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(), box.folder(enabled: false, path: box.path("drugi"))])
        let out = box.run(.validate)
        #expect(out.exitCode == 0)
        #expect(out.lines == ["reguły plikowe OK: 2 folderów (włączonych 1), 2 reguł (wyłączonych 0, zablokowanych 0)"])
    }

    @Test func missingBrokenAndUnsafeFilesHaveTheirOwnExitCodes() throws {
        let box = try Box(); defer { box.cleanup() }
        #expect(box.run(.validate).exitCode == 66)
        try Data("folders: [niepoprawne".utf8).write(to: box.rules)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.rules.path)
        #expect(box.run(.validate).exitCode == 65)
        try box.write([box.folder()])
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: box.rules.path)   // zapis dla innych
        let unsafe = box.run(.validate)
        #expect(unsafe.exitCode == 65 && unsafe.lines.joined().contains("błąd reguł plikowych"))
    }

    @Test func planShowsWhatWouldHappenAndChangesNothing() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(preview: false)])                         // nawet folder z wykonaniem jest tylko planowany
        try box.file("in/a.txt")
        let out = box.run(.plan(folder: nil))
        #expect(out.exitCode == 0)
        #expect(out.lines.first == "a.txt | Do archiwum | przenieś → \(box.path("archiwum/a.txt")) | podgląd")
        #expect(out.lines.last == "\(box.path("in")): 1 plików, pasuje 1, akcji 1, błędów 0")
        #expect(box.exists("in/a.txt") && !box.exists("archiwum"))
        #expect(!box.exists("hist"))                                         // prawdziwy dziennik nietknięty, nawet niezałożony
    }

    @Test func planDoesNotAddPreviewEntriesToAnExistingRealHistory() throws {
        let box = try Box(); defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.history.deletingLastPathComponent(), withIntermediateDirectories: true)
        let real = try FileHistoryStore(path: box.history.path)
        try box.write([box.folder()])
        try box.file("in/a.txt")
        _ = box.run(.plan(folder: nil))
        #expect(try real.count() == 0)
    }

    @Test func runOnAPreviewOnlyFolderOnlyPreviewsAndSaysSo() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(preview: true)])
        try box.file("in/a.txt")
        let out = box.run(.run(folder: nil))
        #expect(out.lines.contains { $0.contains("preview_only") })
        #expect(box.exists("in/a.txt") && !box.exists("archiwum/a.txt"))
    }

    @Test func runOnARealFolderMovesTheFileAndLogsIt() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(preview: false)])
        try box.file("in/a.txt")
        let out = box.run(.run(folder: nil))
        #expect(out.exitCode == 0 && out.lines.contains { $0.hasSuffix("| wykonano") })
        #expect(box.exists("archiwum/a.txt") && !box.exists("in/a.txt"))
        #expect(try FileHistoryStore(path: box.history.path).count() == 1)
    }

    @Test func baselineMakesExistingFilesCountAsProcessedButNotNewOnes() throws {
        let box = try Box(); defer { box.cleanup() }
        let folder = box.folder(preview: false)
        try box.write([folder])
        let old = try box.file("in/stary.txt")
        let marked = box.run(.baseline(folder: nil))
        #expect(marked.exitCode == 0)
        #expect(marked.lines.contains { $0.contains("zapisano 1 znaczników") })
        Thread.sleep(forTimeInterval: 0.2)
        let new = try box.file("in/nowy.txt")
        // Zwykłe przetwarzanie (jak skan demona, bez `force`): stary plik jest „już zastosowany”, nowy pasuje.
        let history = try FileHistoryStore(path: box.history.path)
        let processor = FileRuleProcessor(history: history)
        var reserved = Set<String>()
        let oldResult = processor.process(path: old, in: folder, dryRun: false, reserved: &reserved)
        var reservedNew = Set<String>()
        let newResult = processor.process(path: new, in: folder, dryRun: false, reserved: &reservedNew)
        #expect(oldResult.matched.isEmpty)
        #expect(box.exists("in/stary.txt"))
        #expect(!newResult.matched.isEmpty)
        #expect(box.exists("archiwum/nowy.txt"))
    }

    @Test func baselineFollowsTheFoldersSubfolderDepth() throws {
        let box = try Box(); defer { box.cleanup() }
        var folder = box.folder(preview: false)
        folder.recursionDepth = 1
        try box.write([folder])
        let nested = try box.file("in/sub/zagniezdzony.txt")
        try box.file("in/sub/glebiej/poza.txt")                                              // poziom 2: poza zasięgiem
        let marked = box.run(.baseline(folder: nil))
        #expect(marked.lines.contains { $0.contains("zapisano 3 znaczników") }, "\(marked.lines)")   // „sub”, „sub/glebiej” i plik w „sub”
        let history = try FileHistoryStore(path: box.history.path)
        var reserved = Set<String>()
        let result = FileRuleProcessor(history: history).process(path: nested, in: folder, dryRun: false, reserved: &reserved)
        #expect(result.matched.isEmpty && box.exists("in/sub/zagniezdzony.txt"))
    }

    @Test func aFolderCanBeChosenByPathOrIdPrefixAndUnknownOnesAreRejected() throws {
        let box = try Box(); defer { box.cleanup() }
        let id = UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")!
        try FileManager.default.createDirectory(atPath: box.path("drugi"), withIntermediateDirectories: true)
        try box.write([box.folder(id: id), box.folder(path: box.path("drugi"))])
        try box.file("in/a.txt"); try box.file("drugi/b.txt")
        let byPath = box.run(.plan(folder: box.path("drugi")))
        #expect(byPath.lines.first?.hasPrefix("b.txt") == true && !byPath.lines.joined().contains("a.txt"))
        let byID = box.run(.plan(folder: "abcdef12"))
        #expect(byID.lines.first?.hasPrefix("a.txt") == true)
        #expect(box.run(.plan(folder: "/nie/ma")).exitCode == 64)
    }

    @Test func aFolderOnAnUnmountedDiskIsReportedAndSkipped() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(path: "/Volumes/__autoMateNieMaTegoDysku__/in")])
        let out = box.run(.plan(folder: nil))
        #expect(out.exitCode == 0 && out.lines == ["/Volumes/__autoMateNieMaTegoDysku__/in: pominięty (dysk niezamontowany: __autoMateNieMaTegoDysku__)"])
    }

    @Test func noEnabledFolderIsAnError() throws {
        let box = try Box(); defer { box.cleanup() }
        try box.write([box.folder(enabled: false)])
        #expect(box.run(.plan(folder: nil)).exitCode == 64)
    }
}

/// Prywatne eksporty Hazela są poza gitem: bez nich te zestawy są pomijane.
private let hasHazelFixtures = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AutoMateHazelImportTests/Fixtures").path)

@Suite(.enabled(if: hasHazelFixtures)) struct FilesCommandImportTests {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("AutoMateHazelImportTests/Fixtures")
    private func sample(_ name: String) -> String { fixtures.appendingPathComponent(name).path }

    private func box() throws -> (URL, URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hzimport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("in"), withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("file-rules.yaml"), dir.appendingPathComponent("hist.sqlite"))
    }

    @Test func withoutAFolderItOnlyReportsAndWritesNothing() throws {
        let (dir, rules, history) = try box(); defer { try? FileManager.default.removeItem(at: dir) }
        let out = FilesCommand.execute(.importHazel(file: sample("Downloads.hazelrules"), folder: nil), rulesURL: rules, historyURL: history)
        #expect(out.exitCode == 0)
        #expect(out.lines.contains("[ok] DMG Files"))
        #expect(out.lines.contains("[ok] Convert HEIC"))
        #expect(out.lines.contains { $0.hasPrefix("razem 5 reguł: gotowych 5, wymaga poprawki 0") })
        let photos = FilesCommand.execute(.importHazel(file: sample("jpeg.hazelrules"), folder: nil), rulesURL: rules, historyURL: history)
        #expect(photos.lines.contains("[ok] Import into Photos"))
        #expect(!FileManager.default.fileExists(atPath: rules.path))
    }

    @Test func withAFolderTheRulesLandInAPreviewOnlyFolderAndAreNotDuplicatedOnRepeat() throws {
        let (dir, rulesURL, history) = try box(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("in").path
        let first = FilesCommand.execute(.importHazel(file: sample("DMGs.hazelrules"), folder: folder), rulesURL: rulesURL, historyURL: history)
        #expect(first.exitCode == 0 && first.lines.last?.contains("zapisano 1 z 1") == true)
        let set = try FileRuleStore(url: rulesURL).load()
        #expect(set.folders.count == 1 && set.folders[0].previewOnly && set.folders[0].rules.map(\.name) == ["DMG Files"])
        let again = FilesCommand.execute(.importHazel(file: sample("DMGs.hazelrules"), folder: folder), rulesURL: rulesURL, historyURL: history)
        #expect(again.lines.last?.contains("zapisano 0 z 1") == true)
        #expect(try FileRuleStore(url: rulesURL).load().folders[0].rules.count == 1)
        #expect(FilesCommand.execute(.validate, rulesURL: rulesURL, historyURL: history).exitCode == 0)      // plik przechodzi walidację
    }

    @Test func anImportedSortRuleSortsFilesIntoSubfoldersByExtensionInAPlan() throws {
        let (dir, rulesURL, history) = try box(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("in").path
        try Data("x".utf8).write(to: dir.appendingPathComponent("in/zdjecie.jpg"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("in/Projekt"), withIntermediateDirectories: true)   // folder: reguła go pomija
        _ = FilesCommand.execute(.importHazel(file: sample("Documents.hazelrules"), folder: folder), rulesURL: rulesURL, historyURL: history)
        // nowy folder jest w trybie podglądu, więc stan „włączona” z importu jest zachowany; plan i tak niczego nie zmienia
        let store = FileRuleStore(url: rulesURL)
        var set = try store.load()
        #expect(set.folders[0].previewOnly)
        for index in set.folders[0].rules.indices { set.folders[0].rules[index].enabled = true }
        try store.save(set)
        let plan = FilesCommand.execute(.plan(folder: nil), rulesURL: rulesURL, historyURL: history)
        #expect(plan.exitCode == 0)
        #expect(plan.lines.contains { $0.hasPrefix("zdjecie.jpg | Sort | sortuj do podfolderu → ") && $0.hasSuffix("/in/jpg/zdjecie.jpg | podgląd") })
        #expect(!plan.lines.contains { $0.hasPrefix("Projekt |") })
    }

    @Test func missingAndForeignFilesAreRejected() throws {
        let (dir, rules, history) = try box(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(FilesCommand.execute(.importHazel(file: dir.appendingPathComponent("brak.hazelrules").path, folder: nil), rulesURL: rules, historyURL: history).exitCode == 66)
        let junk = dir.appendingPathComponent("smiec.hazelrules")
        try Data("to nie jest archiwum".utf8).write(to: junk)
        #expect(FilesCommand.execute(.importHazel(file: junk.path, folder: nil), rulesURL: rules, historyURL: history).exitCode == 65)
    }
}
