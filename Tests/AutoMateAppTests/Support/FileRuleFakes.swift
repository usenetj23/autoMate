import AutoMateApp
import AutoMateCore
import AutoMateFiles
import AutoMateSources
import Foundation

final class FakeFolderWatcher: FolderWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []
    private(set) var cancelled = 0
    private(set) var watchCalls = 0

    private struct Watch: FolderWatch {
        let onCancel: @Sendable () -> Void
        func cancel() { onCancel() }
    }

    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        lock.withLock { paths.insert(path); watchCalls += 1 }
        return Watch { [weak self] in self?.lock.withLock { self?.cancelled += 1; self?.paths.remove(path) } }
    }

    var watched: Set<String> { lock.withLock { paths } }
}

struct NoEnvironment: TimeEnvironmentProviding {
    func start(onChange: @escaping @Sendable () -> Void) {}
    func stop() {}
}

final class FakeListing: VolumeListing, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [MountedVolume]
    init(_ volumes: [MountedVolume] = []) { items = volumes }
    func set(_ volumes: [MountedVolume]) { lock.withLock { items = volumes } }
    func mountedVolumes() -> [MountedVolume] { lock.withLock { items } }
}

/// Zmienna treść pliku reguł podawana hostowi (albo błąd odczytu).
final class FakeRulesFile: @unchecked Sendable {
    private let lock = NSLock()
    private var current = FileRead(text: nil)
    func set(text: String?) { lock.withLock { current = FileRead(text: text) } }
    func set(error: String) { lock.withLock { current = FileRead(error: error) } }
    func read() -> FileRead { lock.withLock { current } }
}

/// Rejestr utworzonych silników: które foldery dostały i ile razy je budowano.
final class EngineSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[WatchedFolder]] = []
    func record(_ folders: [WatchedFolder]) { lock.withLock { all.append(folders) } }
    var builds: [[WatchedFolder]] { lock.withLock { all } }
}
