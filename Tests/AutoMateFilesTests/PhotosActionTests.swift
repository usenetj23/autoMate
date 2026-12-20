import Foundation
import Testing
@testable import AutoMateFiles

private final class FakePhotos: PhotoImporting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var imports: [(path: String, album: String?)] = []
    var failure: PhotoImportError?
    func importFile(at path: String, album: String?) throws {
        if let failure { throw failure }
        lock.withLock { imports.append((path, album)) }
    }
}

private struct Rig {
    let box: FSBox
    let history: FileHistoryStore
    let photos = FakePhotos()
    let executor: FileActionExecutor
    let planner: FilePlanner

    init() throws {
        box = try FSBox()
        history = try FileHistoryStore(path: ":memory:")
        let operations = FSBoxOperations(trashFolder: box.path("kosz"))
        executor = FileActionExecutor(operations: operations, history: history, photos: photos)
        planner = FilePlanner(exists: { operations.exists($0) })
    }

    func run(_ action: FileAction, on path: String, dryRun: Bool = false) throws -> ActionOutcome {
        let rule = FileRule(name: "Zdjęcia", actions: [action])
        var reserved = Set<String>()
        let plan = planner.plan(rule, for: try SystemFileAttributes().read(path: path), now: Date(), reserved: &reserved)
        return executor.execute(plan, rule: rule, folderID: UUID(), dryRun: dryRun)[0]
    }
}

@Suite struct PhotosActionTests {
    @Test func modelAndValidation() {
        #expect(FileAction.importToPhotos(album: "Imported").kindName == "importToPhotos")
        #expect(FileAction.importToPhotos(album: nil).problem == nil && FileAction.importToPhotos(album: "Imported").problem == nil)
        #expect(FileAction.importToPhotos(album: "   ").problem != nil)                    // pusta nazwa albumu to błąd, a nie „bez albumu”
        #expect(FileAction.importToPhotos(album: "a\nb").problem != nil)
    }

    @Test func theFileSurvivesTheYAML() throws {
        let actions: [FileAction] = [.importToPhotos(album: nil), .importToPhotos(album: "Zdjęcia \"2026\"")]
        let set = FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [FileRule(name: "R", actions: actions)])])
        let parsed = try FileRuleFile.parse(yaml: FileRuleFile.encode(set))
        #expect(parsed == set)
    }

    @Test func importingCallsThePhotoLibraryWithTheFileAndAlbumAndKeepsTheOriginal() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.jpg")
        let outcome = try rig.run(.importToPhotos(album: "Imported"), on: file)
        #expect(outcome.status == .applied)
        #expect(rig.photos.imports.count == 1 && rig.photos.imports[0].path == file && rig.photos.imports[0].album == "Imported")
        #expect(rig.box.exists("in/a.jpg"))                                               // oryginał zostaje (kasowanie to osobna akcja)
        let entry = try #require(try rig.history.entries().first)
        #expect(entry.action == "importToPhotos" && !entry.undoable)
    }

    @Test func aDryRunNeverTouchesThePhotoLibrary() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.jpg")
        let outcome = try rig.run(.importToPhotos(album: nil), on: file, dryRun: true)
        #expect(outcome.status == .previewed && rig.photos.imports.isEmpty)
        #expect(outcome.planned.note?.contains("Zdjęć") == true)
    }

    @Test func aDeniedLibraryFailsWithAnExplanationAndStopsTheRule() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.jpg")
        rig.photos.failure = .accessDenied
        let outcome = try rig.run(.importToPhotos(album: nil), on: file)
        #expect(outcome.status == .failed && outcome.message?.contains("Zdjęcia") == true && outcome.message?.contains("zgod") == true)
    }

    @Test func unsupportedFilesFailCleanly() throws {
        let rig = try Rig(); defer { rig.box.cleanup() }
        let file = try rig.box.file("in/a.txt")
        rig.photos.failure = .unsupportedFile("a.txt")
        let outcome = try rig.run(.importToPhotos(album: nil), on: file)
        #expect(outcome.status == .failed && outcome.message?.contains("a.txt") == true)
    }

    @Test func photoKindsAreClassifiedByType() {
        #expect(SystemPhotoImporter.mediaKind(forPathExtension: "JPG") == .image && SystemPhotoImporter.mediaKind(forPathExtension: "heic") == .image)
        #expect(SystemPhotoImporter.mediaKind(forPathExtension: "mov") == .video && SystemPhotoImporter.mediaKind(forPathExtension: "MP4") == .video)
        #expect(SystemPhotoImporter.mediaKind(forPathExtension: "txt") == nil && SystemPhotoImporter.mediaKind(forPathExtension: "") == nil)
    }
}
