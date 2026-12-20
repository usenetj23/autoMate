import Foundation
import Testing
import AutoMateFiles
@testable import AutoMateApp

@Suite struct FileRuleStoreTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("frs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Stałe identyfikatory: porównania zestawów w testach nie mogą zależeć od świeżych UUID.
    private func set(_ name: String = "R") -> FileRuleSet {
        FileRuleSet(folders: [WatchedFolder(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, path: "/Users/x/Downloads",
            rules: [FileRule(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!, name: name, actions: [.trash])])])
    }

    @Test func savesAtomicallyWithPrivateModeAndLoadsBack() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileRuleStore(url: dir.appendingPathComponent("file-rules.yaml"))
        #expect(try store.load() == FileRuleSet())                                    // brak pliku = pusty zestaw
        try store.save(set())
        #expect(try store.load() == set())
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("file-rules.yaml").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func keepsTheLastGoodVersionAsABackup() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("file-rules.yaml")
        let store = FileRuleStore(url: url)
        try store.save(set("Pierwsza"))
        try store.save(set("Druga"))
        let backup = try String(contentsOf: dir.appendingPathComponent("file-rules.yaml.bak"), encoding: .utf8)
        #expect(try FileRuleFile.parse(yaml: backup) == set("Pierwsza"))
        // Zepsuty plik nie zastępuje kopii ostatniej dobrej wersji.
        try Data("version: 1\nfoldery: x\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try store.save(set("Trzecia"))
        let kept = try String(contentsOf: dir.appendingPathComponent("file-rules.yaml.bak"), encoding: .utf8)
        #expect(try FileRuleFile.parse(yaml: kept) == set("Pierwsza"))
    }

    @Test func refusesToSaveAnInvalidSetAndLeavesTheFileUntouched() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileRuleStore(url: dir.appendingPathComponent("file-rules.yaml"))
        try store.save(set())
        let bad = FileRuleSet(folders: [WatchedFolder(path: "względna", rules: [FileRule(name: "", actions: [])])])
        #expect(throws: FileRuleFileError.self) { try store.save(bad) }
        #expect(try store.load() == set())
    }

    @Test func aBlockedRuleDoesNotStopTheSaveAndIsPreserved() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("file-rules.yaml")
        let yaml = """
        version: 1
        folders:
          - id: 11111111-1111-1111-1111-111111111111
            path: "/Users/x/Downloads"
            rules:
              - id: 33333333-3333-3333-3333-333333333333
                name: "Przyszłość"
                actions: [{teleport: {to: "sftp://x"}}]
        """
        try Data(yaml.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let store = FileRuleStore(url: url)
        var loaded = try store.load()
        loaded.folders[0].rules.append(FileRule(name: "Nowa", actions: [.trash]))
        try store.save(loaded)
        let again = try store.load()
        #expect(again.folders[0].rules.count == 2 && again.folders[0].rules[0].isBlocked)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("teleport"))
    }

    @Test func refusesAFileThatOthersCanWriteTo() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("file-rules.yaml")
        try Data("version: 1\nfolders: []\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        #expect(throws: FileRuleFileError.self) { try FileRuleStore(url: url).load() }
    }
}
