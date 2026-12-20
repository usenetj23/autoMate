import Foundation
@testable import AutoMateFiles

/// Piaskownica na prawdziwe pliki dla testów silnika (osobna od prywatnych kopii w starszych testach).
final class FSBox: @unchecked Sendable {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fsbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func path(_ name: String) -> String { root.appendingPathComponent(name).path }
    @discardableResult
    func file(_ name: String, _ content: String = "treść") throws -> String {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url.path
    }
    func read(_ name: String) -> String? { try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

/// Operacje prawdziwe; Kosz to folder `kosz` w piaskownicy (test nie może zaśmiecać prawdziwego Kosza).
final class FSBoxOperations: FileOperating, @unchecked Sendable {
    let live = LiveFileOperations()
    let trashFolder: String
    private let lock = NSLock()
    private var failing: Set<String> = []
    init(trashFolder: String) { self.trashFolder = trashFolder }
    /// Przeniesienie do tej ścieżki się nie uda (np. brak uprawnień).
    func failMove(to path: String) { lock.withLock { _ = failing.insert(path) } }
    func exists(_ path: String) -> Bool { live.exists(path) }
    func createDirectory(_ path: String) throws { try live.createDirectory(path) }
    func move(_ source: String, to destination: String) throws {
        if lock.withLock({ failing.contains(destination) }) { throw CocoaError(.fileWriteNoPermission) }
        try live.move(source, to: destination)
    }
    func copy(_ source: String, to destination: String) throws { try live.copy(source, to: destination) }
    func trash(_ path: String) throws -> String {
        try live.createDirectory(trashFolder)
        let target = (trashFolder as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        try live.move(path, to: target)
        return target
    }
    func tags(at path: String) -> [String] { live.tags(at: path) }
    func setTags(_ tags: [String], at path: String) throws { try live.setTags(tags, at: path) }
    func colorLabel(at path: String) -> Int { live.colorLabel(at: path) }
    func setColorLabel(_ label: Int, at path: String) throws { try live.setColorLabel(label, at: path) }
    func identity(of path: String) -> FileIdentity? { live.identity(of: path) }
    func isEmptyDirectory(_ path: String) -> Bool { live.isEmptyDirectory(path) }
    func removeEmptyDirectory(_ path: String) throws { try live.removeEmptyDirectory(path) }
}
