import Foundation
import Testing

@testable import AutoMateApp

@Suite struct VolumeIdentityStoreTests {
    private func store() -> (VolumeIdentityStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("volid-\(UUID().uuidString)")
        return (VolumeIdentityStore(url: dir.appendingPathComponent("sub/volume-identities.json")), dir)
    }

    @Test func missingOrCorruptFileIsEmpty() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(store.load().isEmpty)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("{niepełny".utf8).write(to: dir.appendingPathComponent("sub/volume-identities.json"))
        #expect(store.load().isEmpty)
    }

    @Test func rememberedIdentitiesSurviveAReloadAndTheFileIsPrivate() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try store.remember(name: "Backup", uuid: "U1"))
        #expect(try store.remember(name: "Dysk Zewnętrzny", uuid: "U2"))
        #expect(store.load() == ["Backup": "U1", "Dysk Zewnętrzny": "U2"])
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("sub/volume-identities.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func theFirstIdentityWinsAndAForeignDiskNeverReplacesIt() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try store.remember(name: "Backup", uuid: "U1"))
        #expect(try store.remember(name: "Backup", uuid: "U1"))                 // ten sam dysk: bez zmian, nadal true
        #expect(try store.remember(name: "Backup", uuid: "OBCY") == false)       // inny dysk pod tą nazwą: odmowa
        #expect(store.load() == ["Backup": "U1"])
    }

    @Test func forgetRemovesAnEntryAndIgnoresUnknownNames() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try store.remember(name: "Backup", uuid: "U1")
        try store.forget(name: "Nie ma")
        #expect(store.load() == ["Backup": "U1"])
        try store.forget(name: "Backup")
        #expect(store.load().isEmpty)
    }

    @Test func aCorruptFileIsNeverOverwrittenByARemember() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sub/volume-identities.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{niepełny".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.remember(name: "Backup", uuid: "U1") }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{niepełny")           // plik nietknięty
        #expect(store.load().isEmpty)
    }

    @Test func rememberingAnUnchangedIdentityDoesNotRewriteTheFile() throws {
        let (store, dir) = store(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try store.remember(name: "Backup", uuid: "U1")
        let file = dir.appendingPathComponent("sub/volume-identities.json")
        let past = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        _ = try store.remember(name: "Backup", uuid: "U1")
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(modified == past)
    }
}
