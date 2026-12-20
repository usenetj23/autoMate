import Foundation
import Testing

@testable import AutoMateUI

@Suite struct FullDiskAccessProbeTests {
    private func makeHome() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fda-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    @Test func listableProtectedDirectoryMeansGranted() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/Library/Safari", withIntermediateDirectories: true)
        #expect(LivePermissionCatalog.hasFullDiskAccess(home: home))
    }

    @Test func noProtectedDirectoryMeansNotGranted() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(atPath: home) }
        #expect(!LivePermissionCatalog.hasFullDiskAccess(home: home))
    }

    @Test func unreadableProtectedDirectoryMeansDenied() throws {
        let home = try makeHome()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home + "/Library/Safari")
            try? FileManager.default.removeItem(atPath: home)
        }
        try FileManager.default.createDirectory(atPath: home + "/Library/Safari", withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home + "/Library/Safari")
        #expect(!LivePermissionCatalog.hasFullDiskAccess(home: home))
    }
}
