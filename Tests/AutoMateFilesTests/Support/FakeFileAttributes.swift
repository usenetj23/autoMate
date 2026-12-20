import Foundation
@testable import AutoMateFiles

/// Atrapa systemu plików: zdjęcia zadane z góry, brak wpisu = „nie ma pliku”.
final class FakeFileAttributes: FileAttributeReading, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: FileSnapshot] = [:]
    private(set) var reads: [String] = []

    init(_ snapshots: [FileSnapshot] = []) { for snapshot in snapshots { files[snapshot.path] = snapshot } }

    func set(_ snapshot: FileSnapshot) { lock.withLock { files[snapshot.path] = snapshot } }
    func remove(_ path: String) { lock.withLock { files[path] = nil } }

    func read(path: String) throws -> FileSnapshot {
        try lock.withLock {
            reads.append(path)
            guard let snapshot = files[path] else { throw FileAttributeError.notFound(path) }
            return snapshot
        }
    }
}
