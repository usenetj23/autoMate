import Foundation
import Testing
@testable import AutoMateSources

/// Prawdziwy FSEvents: tryb reguł plikowych widzi foldery i zmiany samych atrybutów (tagi), których wyzwalacze nie potrzebują.
@Suite(.timeLimit(.minutes(1))) struct FileRulesWatchModeTests {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []
        func add(_ changes: [FolderKeys.Change]) { lock.withLock { paths.formUnion(changes.map(\.path)) } }
        func contains(_ path: String) -> Bool { lock.withLock { paths.contains(path) } }
    }

    private func waitFor(_ seen: Seen, _ path: String) -> Bool {
        for _ in 0..<100 where !seen.contains(path) { usleep(50_000) }
        return seen.contains(path)
    }

    @Test func foldersAndAttributeChangesAreReported() throws {
        let created = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: created, withIntermediateDirectories: true)
        let root = FolderTarget.realPath(created)                         // /private/var…, jak podaje FSEvents
        defer { try? FileManager.default.removeItem(atPath: root) }
        let file = root + "/a.txt"
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        usleep(300_000)                                                     // zapis pliku przed startem strumienia
        let seen = Seen()
        let watch = try SystemFolderWatcher(mode: .fileRules).watch(path: root) { seen.add($0) }
        defer { watch.cancel() }
        try FileManager.default.createDirectory(atPath: root + "/Nowy folder", withIntermediateDirectories: false)
        #expect(waitFor(seen, root + "/Nowy folder"))
        #expect(setxattr(file, "pl.automate.test", "1", 1, 0, 0) == 0)
        #expect(waitFor(seen, file))
    }
}
