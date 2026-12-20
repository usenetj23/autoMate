import Darwin
import Foundation
import Testing
@testable import AutoMateHazelImport

@Suite struct HazelFolderLocatorTests {
    @Test func parsesOnlyRuleFileNames() {
        #expect(HazelFolderID(fileName: "16777232-975849.hazelrules") == HazelFolderID(device: 16777232, inode: 975849))
        #expect(HazelFolderID(fileName: "16777232-975849.hazellocalrulesdb") == nil)
        #expect(HazelFolderID(fileName: "trash-AB-501.hazeldb") == nil)
        #expect(HazelFolderID(fileName: "a-b.hazelrules") == nil)
        #expect(HazelFolderID(fileName: "1-2-3.hazelrules") == nil)
    }

    private func makeTree() throws -> (root: String, deep: String, other: String) {
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("loc-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: raw, withIntermediateDirectories: true)
        let root = String(cString: realpath(raw, nil))
        let deep = root + "/a/b/c/Cel"
        let other = root + "/Pakiet.app/Cel"
        try FileManager.default.createDirectory(atPath: deep, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        return (root, deep, other)
    }

    private func id(of path: String) -> HazelFolderID {
        var info = stat(); lstat(path, &info)
        return HazelFolderID(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    @Test func findsADeepFolderByDeviceAndInode() throws {
        let tree = try makeTree(); defer { try? FileManager.default.removeItem(atPath: tree.root) }
        let wanted = id(of: tree.deep)
        let found = HazelFolderLocator().locate([wanted])
        #expect(found[wanted] == tree.deep)
    }

    @Test func aMatchingInodeOnAnotherDeviceIsNotAMatch() throws {
        let tree = try makeTree(); defer { try? FileManager.default.removeItem(atPath: tree.root) }
        var wanted = id(of: tree.deep); wanted.device += 1
        #expect(HazelFolderLocator().locate([wanted]).isEmpty)
    }

    @Test func aDeletedFolderIsNotReturned() throws {
        let tree = try makeTree()
        let wanted = id(of: tree.deep)
        try FileManager.default.removeItem(atPath: tree.root)
        #expect(HazelFolderLocator().locate([wanted]).isEmpty)
    }

    @Test func foldersInsidePackagesAreFoundToo() throws {
        let tree = try makeTree(); defer { try? FileManager.default.removeItem(atPath: tree.root) }
        #expect(HazelFolderLocator().locate([id(of: tree.other)])[id(of: tree.other)] == tree.other)
    }

    @Test func libraryScanPairsFilesWithTheirFolders() throws {
        let tree = try makeTree(); defer { try? FileManager.default.removeItem(atPath: tree.root) }
        let wanted = id(of: tree.deep)
        let lib = tree.root + "/lib"
        try FileManager.default.createDirectory(atPath: lib, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lib + "/\(wanted.device)-\(wanted.inode).hazelrules", contents: Data())
        FileManager.default.createFile(atPath: lib + "/99-99.hazelrules", contents: Data())
        FileManager.default.createFile(atPath: lib + "/license", contents: Data())
        let entries = HazelLibrary.scan(directory: URL(fileURLWithPath: lib))
        #expect(entries.count == 2)
        #expect(entries.first { $0.id == wanted }?.folderPath == tree.deep)
        #expect(entries.first { $0.id.device == 99 }?.folderPath == nil)
    }
}
