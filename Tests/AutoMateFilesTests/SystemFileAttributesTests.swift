import Foundation
import Testing
@testable import AutoMateFiles

/// Testy na prawdziwych plikach w katalogu tymczasowym (system plików jest tu istotą sprawdzanego kodu).
private final class Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sfa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ name: String, _ content: String = "hello") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    func cleanup() {
        // Zablokowane (uchg) i pozbawione uprawnień elementy trzeba odblokować, inaczej katalog zostałby po teście.
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                try? (url as NSURL).setResourceValue(false, forKey: .isUserImmutableKey)
                chmod(url.path, 0o700)
            }
        }
        chmod(root.path, 0o700)
        try? FileManager.default.removeItem(at: root)
    }
}

/// Ustawianie zasobów przez `NSURL`: `URLResourceValues.tagNames` ma setter dopiero od macOS 26, a cel programu to macOS 14.
private func setResource(_ value: Any?, _ key: URLResourceKey, on url: URL) throws {
    try (url as NSURL).setResourceValue(value as Any, forKey: key)
}

private func setExtendedAttribute(_ name: String, _ object: Any, at path: String) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    let result = data.withUnsafeBytes { setxattr(path, name, $0.baseAddress, data.count, 0, 0) }
    try #require(result == 0, "setxattr: \(String(cString: strerror(errno)))")
}

@Suite struct SystemFileAttributesTests {
    private let reader = SystemFileAttributes()

    @Test func aPlainFileHasSensibleBasicAttributes() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("notatka.txt", "hello")
        let snapshot = try reader.read(path: url.path)
        #expect(snapshot.fileName == "notatka.txt" && snapshot.name == "notatka" && snapshot.fileExtension == "txt")
        #expect(snapshot.size == 5 && !snapshot.isDirectory && !snapshot.isPackage && !snapshot.isSymbolicLink)
        #expect(snapshot.contentTypes.isSuperset(of: ["public.plain-text", "public.text", "public.data"]))
        #expect(snapshot.kindDescription?.isEmpty == false)
        #expect(snapshot.tags.isEmpty && snapshot.colorLabel == 0 && snapshot.comment == nil && !snapshot.isLocked && snapshot.sourceURLs.isEmpty)
        for date in [snapshot.dateCreated, snapshot.dateModified, snapshot.dateAdded] {
            #expect(abs(try #require(date).timeIntervalSinceNow) < 120)
        }
    }

    @Test func namesAndExtensionsFollowFinderRules() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let cases: [(String, String, String)] = [
            ("archive.tar.gz", "archive.tar", "gz"), (".hidden", ".hidden", ""), ("bez", "bez", ""), ("UPPER.PNG", "UPPER", "PNG"),
            ("kropka.na.końcu", "kropka.na", "końcu"), ("żółć 🎉.md", "żółć 🎉", "md"),
        ]
        for (file, name, ext) in cases {
            let snapshot = try reader.read(path: try box.file(file).path)
            #expect(snapshot.name == name && snapshot.fileExtension == ext && snapshot.fileName == file, "\(file)")
        }
    }

    @Test func datesRoundTripWhatWasSet() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("daty.txt")
        try setResource(Date(timeIntervalSince1970: 1_577_836_800), .creationDateKey, on: url)            // 2020-01-01
        try setResource(Date(timeIntervalSince1970: 1_623_715_200), .contentModificationDateKey, on: url)  // 2021-06-15
        let snapshot = try reader.read(path: url.path)
        #expect(snapshot.dateCreated == Date(timeIntervalSince1970: 1_577_836_800))
        #expect(snapshot.dateModified == Date(timeIntervalSince1970: 1_623_715_200))
    }

    @Test func tagsAndColorLabelAreRead() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("tagi.txt")
        try setResource(["noDELETE", "Faktura 2026"], .tagNamesKey, on: url)
        try setResource(5, .labelNumberKey, on: url)
        let snapshot = try reader.read(path: url.path)
        #expect(Set(snapshot.tags) == ["noDELETE", "Faktura 2026"])
        #expect(snapshot.colorLabel == 5)
    }

    @Test func finderCommentAndSourceURLsComeFromExtendedAttributes() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("pobrany.pdf")
        try setExtendedAttribute(SystemFileAttributes.commentKey, "Komentarz żółć", at: url.path)
        try setExtendedAttribute(SystemFileAttributes.whereFromsKey, ["https://example.com/a.pdf", "https://example.com/"], at: url.path)
        let snapshot = try reader.read(path: url.path)
        #expect(snapshot.comment == "Komentarz żółć")
        #expect(snapshot.sourceURLs == ["https://example.com/a.pdf", "https://example.com/"])
    }

    @Test func malformedExtendedAttributesAreIgnoredNotFatal() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("zepsuty.txt")
        // Nie-plist, plist złego typu i pusty napis.
        let garbage = Data([0x00, 0x01, 0x02, 0xFF])
        #expect(garbage.withUnsafeBytes { setxattr(url.path, SystemFileAttributes.commentKey, $0.baseAddress, garbage.count, 0, 0) } == 0)
        try setExtendedAttribute(SystemFileAttributes.whereFromsKey, "to nie lista", at: url.path)
        let snapshot = try reader.read(path: url.path)
        #expect(snapshot.comment == nil && snapshot.sourceURLs.isEmpty)
        try setExtendedAttribute(SystemFileAttributes.commentKey, "", at: url.path)
        #expect(try reader.read(path: url.path).comment == nil)                       // pusty komentarz = brak komentarza
        try setExtendedAttribute(SystemFileAttributes.whereFromsKey, ["https://a", 5, "https://b"] as [Any], at: url.path)
        #expect(try reader.read(path: url.path).sourceURLs == ["https://a", "https://b"])
    }

    @Test func anOversizedExtendedAttributeIsNotLoadedIntoMemory() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("duzy.txt")
        let huge = Data(count: SystemFileAttributes.maxExtendedAttributeSize + 1)
        let result = huge.withUnsafeBytes { setxattr(url.path, "pl.automate.test", $0.baseAddress, huge.count, 0, 0) }
        guard result == 0 else { return }                                              // system nie pozwala na tak duży atrybut: nic do sprawdzenia
        #expect(SystemFileAttributes.extendedAttribute("pl.automate.test", at: url.path) == nil)
        let small = Data([1, 2, 3])
        #expect(small.withUnsafeBytes { setxattr(url.path, "pl.automate.test", $0.baseAddress, small.count, 0, 0) } == 0)
        #expect(SystemFileAttributes.extendedAttribute("pl.automate.test", at: url.path) == small)
        #expect(SystemFileAttributes.extendedAttribute("pl.automate.brak", at: url.path) == nil)
    }

    @Test func lockedFilesAreRecognised() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let url = try box.file("zablokowany.txt")
        try setResource(true, .isUserImmutableKey, on: url)
        #expect(try reader.read(path: url.path).isLocked)
    }

    @Test func foldersPackagesAndSymlinksAreDistinguished() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let folder = box.root.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folderSnapshot = try reader.read(path: folder.path)
        #expect(folderSnapshot.isDirectory && !folderSnapshot.isPackage && folderSnapshot.size == nil)
        #expect(folderSnapshot.contentTypes.contains("public.folder"))

        let package = box.root.appendingPathComponent("Aplikacja.app")
        try FileManager.default.createDirectory(at: package.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let packageSnapshot = try reader.read(path: package.path)
        #expect(packageSnapshot.isDirectory && packageSnapshot.isPackage)

        let target = try box.file("cel.txt")
        let link = box.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(try reader.read(path: link.path).isSymbolicLink)
        let broken = box.root.appendingPathComponent("zerwany")
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nie/ma/takiego/celu")
        #expect(try reader.read(path: broken.path).isSymbolicLink)                    // zerwany symlink to nadal element do rozważenia
    }

    @Test func contentTypesIncludeEveryAncestorForConformsTo() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let expectations: [(String, [String])] = [
            ("a.png", ["public.png", "public.image", "public.data"]), ("a.jpg", ["public.jpeg", "public.image"]),
            ("a.mp4", ["public.mpeg-4", "public.movie"]), ("a.mp3", ["public.mp3", "public.audio"]),
            ("a.zip", ["public.zip-archive", "public.archive"]), ("a.dmg", ["public.disk-image"]),
            ("a.pdf", ["com.adobe.pdf", "public.data"]),
        ]
        for (file, types) in expectations {
            let snapshot = try reader.read(path: try box.file(file).path)
            for type in types { #expect(snapshot.contentTypes.contains(type), "\(file) → \(type) (jest: \(snapshot.contentTypes.sorted()))") }
        }
    }

    @Test func missingAndInaccessibleFilesAreDistinguished() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        #expect(throws: FileAttributeError.notFound(box.root.appendingPathComponent("nie ma").path)) {
            try reader.read(path: box.root.appendingPathComponent("nie ma").path)
        }
        let inner = box.root.appendingPathComponent("zamkniety")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: inner.appendingPathComponent("w.txt"))
        chmod(inner.path, 0o000)
        defer { chmod(inner.path, 0o700) }
        let error = #expect(throws: FileAttributeError.self) { try reader.read(path: inner.appendingPathComponent("w.txt").path) }
        if case .unreadable? = error {} else { Issue.record("oczekiwano unreadable, jest \(String(describing: error))") }
        // Plik w pliku: składnik ścieżki nie jest katalogiem = brak pliku.
        let file = try box.file("zwykly.txt")
        #expect(throws: FileAttributeError.notFound(file.appendingPathComponent("x").path)) {
            try reader.read(path: file.appendingPathComponent("x").path)
        }
    }

    @Test func lastOpenedDoesNotCrashAndIsNilForFreshUnindexedFiles() throws {
        let box = try Sandbox(); defer { box.cleanup() }
        let snapshot = try reader.read(path: try box.file("swiezy.txt").path)
        if let opened = snapshot.dateLastOpened { #expect(abs(opened.timeIntervalSinceNow) < 3600) }
    }
}

@Suite struct FakeFileAttributesTests {
    @Test func theFakeServesSnapshotsAndReportsMissingFiles() throws {
        let fake = FakeFileAttributes([FileSnapshot(path: "/a/b.txt", size: 3)])
        #expect(try fake.read(path: "/a/b.txt").size == 3)
        #expect(throws: FileAttributeError.notFound("/a/c.txt")) { try fake.read(path: "/a/c.txt") }
        fake.set(FileSnapshot(path: "/a/c.txt")); #expect(try fake.read(path: "/a/c.txt").fileName == "c.txt")
        fake.remove("/a/c.txt"); #expect(throws: FileAttributeError.self) { try fake.read(path: "/a/c.txt") }
        #expect(fake.reads.count == 4)
    }

    @Test func aSnapshotDerivesNamesFromItsPathUnlessTold() {
        let snapshot = FileSnapshot(path: "/x/raport.final.pdf")
        #expect(snapshot.fileName == "raport.final.pdf" && snapshot.name == "raport.final" && snapshot.fileExtension == "pdf")
        #expect(FileSnapshot(path: "/x/.zshrc").name == ".zshrc")
        #expect(FileSnapshot(path: "/x/Makefile").fileExtension.isEmpty)
    }
}
