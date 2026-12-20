import AutoMateTriggers
import Foundation
import Testing
@testable import AutoMateApp

@Suite("TriggerFileStore")
struct TriggerFileStoreTests {
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func sample(_ name: String) -> Trigger {
        Trigger(name: name, kind: .power(batteryThreshold: nil), events: [.acAdapterConnected])
    }

    private func inode(_ url: URL) -> UInt64 {
        var info = stat()
        stat(url.path, &info)
        return UInt64(info.st_ino)
    }

    @Test("zapis tworzy brakujący katalog i ustawia tryb 0600")
    func savePermissions0600() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("nested/triggers.yaml")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
            let text = try store.loadText()
            #expect(text?.hasPrefix("version: 1") == true)
        }
    }

    @Test("zapis podmienia plik atomowo (nowy inode, stary deskryptor czyta starą treść)")
    func saveIsAtomicReplace() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("triggers.yaml")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            let oldInode = inode(url)
            let oldText = try String(contentsOf: url, encoding: .utf8)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            try store.save([sample("B")])

            #expect(inode(url) != oldInode)
            let stillOld = String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
            #expect(stillOld == oldText)
            let newText = try store.loadText()
            #expect(newText != oldText)
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(leftovers.sorted() == ["triggers.yaml", "triggers.yaml.bak"])
        }
    }

    @Test("zapis zostawia kopię poprzedniej, poprawnej treści w trybie 0600")
    func saveKeepsBackupOfValidFile() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("triggers.yaml")
            let backup = dir.appendingPathComponent("triggers.yaml.bak")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            #expect(!FileManager.default.fileExists(atPath: backup.path))   // nie było czego kopiować
            let first = try String(contentsOf: url, encoding: .utf8)

            try store.save([sample("B")])

            #expect(try String(contentsOf: backup, encoding: .utf8) == first)
            let mode = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test("zepsuty plik nie nadpisuje ostatniej dobrej kopii")
    func brokenFileDoesNotReplaceBackup() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("triggers.yaml")
            let backup = dir.appendingPathComponent("triggers.yaml.bak")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            try store.save([sample("B")])
            let good = try String(contentsOf: backup, encoding: .utf8)
            try Data("version: 1\ntriggers: 5\n".utf8).write(to: url)

            try store.save([sample("C")])

            #expect(try String(contentsOf: backup, encoding: .utf8) == good)
        }
    }

    @Test("treść, której parser by nie wczytał, nie trafia na dysk: błąd zapisu i plik bez zmian")
    func unparseableContentIsNotWritten() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("triggers.yaml")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            let before = try String(contentsOf: url, encoding: .utf8)

            #expect(throws: (any Error).self) { try store.save([sample("   ")]) }     // pusta nazwa

            #expect(try String(contentsOf: url, encoding: .utf8) == before)
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(files == ["triggers.yaml"])                                   // bez kopii i plików tymczasowych
        }
    }

    @Test("brak pliku daje nil")
    func missingFileGivesNil() throws {
        try withDirectory { dir in
            let text = try TriggerFileStore(url: dir.appendingPathComponent("triggers.yaml")).loadText()
            #expect(text == nil)
        }
    }

    @Test("plik zapisywalny przez innych jest odrzucany")
    func unsafePermissionsRejected() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("triggers.yaml")
            let store = TriggerFileStore(url: url)
            try store.save([sample("A")])
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
            #expect(throws: (any Error).self) { _ = try store.loadText() }
        }
    }
}
