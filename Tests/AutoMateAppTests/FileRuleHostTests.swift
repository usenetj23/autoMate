import AutoMateFiles
import AutoMateSources
import Foundation
import Testing

@testable import AutoMateApp

private struct Rig {
    let dir: URL
    let watcher = FakeFolderWatcher()
    let listing = FakeListing()
    let file = FakeRulesFile()
    let spy = EngineSpy()
    let host: FileRuleHost

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hosttest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("in"), withIntermediateDirectories: true)
        let history = try FileHistoryStore(path: ":memory:")
        let watcher = self.watcher, file = self.file, spy = self.spy
        let identities = VolumeIdentityStore(url: dir.appendingPathComponent("ids.json"))
        host = FileRuleHost(
            read: { file.read() },
            makeEngine: { folders in
                spy.record(folders)
                return FileRuleEngine(
                    folders: folders, processor: FileRuleProcessor(history: history), history: history, watcher: watcher, environment: NoEnvironment())
            },
            listing: listing, identities: identities)
        self.identitiesURL = dir.appendingPathComponent("ids.json")
    }

    let identitiesURL: URL
    var inPath: String { dir.appendingPathComponent("in").path }

    func yaml(_ folders: [WatchedFolder]) -> String { FileRuleFile.encode(FileRuleSet(folders: folders)) }

    func folder(_ path: String? = nil, enabled: Bool = true, id: UUID = UUID()) -> WatchedFolder {
        WatchedFolder(
            id: id, path: path ?? inPath, enabled: enabled, previewOnly: true,
            rules: [FileRule(name: "R", conditions: .always, actions: [.addTags(["x"])])])
    }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleHostTests {
    @Test func startWithAValidFileWatchesTheEnabledFolders() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        rig.file.set(text: rig.yaml([rig.folder(), rig.folder(rig.dir.appendingPathComponent("wylaczony").path, enabled: false)]))
        await rig.host.start()
        #expect(rig.watcher.watched == [rig.inPath])
        #expect(rig.spy.builds.count == 1)
        await rig.host.stop()
        #expect(rig.watcher.watched.isEmpty)
    }

    @Test func noFileAtAllMeansNoEngineAndNoError() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        await rig.host.start()
        #expect(rig.spy.builds.isEmpty)
        #expect(await rig.host.status() == FileRuleHost.Status(error: nil, folders: [:]))
    }

    @Test func aBrokenFileAtStartReportsTheErrorAndALaterGoodOneStartsTheEngine() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        rig.file.set(text: "folders: [niepoprawne")
        await rig.host.start()
        #expect(await rig.host.status().error != nil && rig.spy.builds.isEmpty)
        rig.file.set(text: rig.yaml([rig.folder()]))
        await rig.host.reload()
        #expect(await rig.host.status().error == nil && rig.watcher.watched == [rig.inPath])
        await rig.host.stop()
    }

    @Test func aBrokenReloadKeepsTheRunningEngineAndReportsTheError() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        rig.file.set(text: rig.yaml([rig.folder()]))
        await rig.host.start()
        rig.file.set(text: "folders: [niepoprawne")
        await rig.host.reload()
        #expect(rig.watcher.watched == [rig.inPath] && rig.spy.builds.count == 1)
        #expect(await rig.host.status().error != nil)
        rig.file.set(error: "odmowa wczytania: plik zapisywalny dla innych")
        await rig.host.reload()
        #expect(await rig.host.status().error == "odmowa wczytania: plik zapisywalny dla innych" && rig.watcher.watched == [rig.inPath])
        await rig.host.stop()
    }

    @Test func identicalTextDoesNotRestartTheEngineButANewOneSwapsIt() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let text = rig.yaml([rig.folder()])
        rig.file.set(text: text)
        await rig.host.start()
        await rig.host.reload()
        #expect(rig.spy.builds.count == 1 && rig.watcher.cancelled == 0)
        rig.file.set(text: rig.yaml([rig.folder(), rig.folder(rig.dir.path)]))
        await rig.host.reload()
        #expect(rig.spy.builds.count == 2 && rig.watcher.cancelled >= 1)
        await rig.host.stop()
    }

    @Test func aFileThatBecomesReadableAgainClearsTheErrorWithoutARestart() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let text = rig.yaml([rig.folder()])
        rig.file.set(text: text)
        await rig.host.start()
        rig.file.set(error: "nie można odczytać")
        await rig.host.reload()
        rig.file.set(text: text)
        await rig.host.reload()
        #expect(await rig.host.status().error == nil && rig.spy.builds.count == 1)
        await rig.host.stop()
    }

    @Test func pausingStopsTheEngineAndResumingStartsItAgain() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        rig.file.set(text: rig.yaml([rig.folder()]))
        await rig.host.start()
        await rig.host.setPaused(true)
        #expect(rig.watcher.watched.isEmpty)
        rig.file.set(text: rig.yaml([rig.folder(), rig.folder(rig.dir.path)]))
        await rig.host.reload()                                                  // przy pauzie tylko zapamiętuje treść
        #expect(rig.watcher.watched.isEmpty)
        await rig.host.setPaused(false)
        #expect(rig.watcher.watched == [rig.inPath, rig.dir.path])
        await rig.host.stop()
    }

    @Test func startingWhilePausedDoesNotStartTheEngine() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        await rig.host.setPaused(true)
        rig.file.set(text: rig.yaml([rig.folder()]))
        await rig.host.start()
        #expect(rig.watcher.watched.isEmpty)
        await rig.host.setPaused(false)
        #expect(rig.watcher.watched == [rig.inPath])
        await rig.host.stop()
    }

    @Test func runNowWorksWhilePausedAndWithoutARunningEngine() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let folder = rig.folder()
        let file = rig.dir.appendingPathComponent("in/a.txt")
        try Data("x".utf8).write(to: file)
        rig.file.set(text: rig.yaml([folder]))
        await rig.host.start()
        await rig.host.setPaused(true)
        let results = await rig.host.runNow(folderID: folder.id, dryRun: true)
        #expect(results.count == 1 && results[0].matched.first?.outcomes.first?.status == .previewed)
        #expect(await rig.host.runNow(folderID: UUID(), dryRun: true).isEmpty)
        await rig.host.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileRuleHostVolumeTests {
    private func vol(_ name: String, _ uuid: String?) -> MountedVolume { MountedVolume(name: name, mountPoint: "/Volumes/\(name)", uuid: uuid) }

    @Test func aFolderOnAMissingDiskIsNotGivenToTheEngineAndIsReportedAsUnavailable() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let onDisk = rig.folder("/Volumes/Backup/in", id: UUID())
        rig.file.set(text: rig.yaml([rig.folder(), onDisk]))
        await rig.host.start()
        #expect(rig.spy.builds.last?.map(\.path) == [rig.inPath])
        #expect(await rig.host.status().folders[onDisk.id] == .unavailable("dysk niezamontowany: Backup"))
        await rig.host.stop()
    }

    @Test func mountingTheDiskBringsTheFolderInAndRemembersItsIdentity() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let onDisk = rig.folder("/Volumes/Backup/in")
        rig.file.set(text: rig.yaml([onDisk]))
        await rig.host.start()
        #expect(rig.spy.builds.isEmpty)
        rig.listing.set([vol("Backup", "U1")])
        await rig.host.volumesChanged()
        #expect(rig.spy.builds.last?.map(\.path) == ["/Volumes/Backup/in"])
        #expect(VolumeIdentityStore(url: rig.identitiesURL).load() == ["Backup": "U1"])
        await rig.host.stop()
    }

    @Test func aForeignDiskUnderAKnownNameIsNeverGivenToTheEngine() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        _ = try VolumeIdentityStore(url: rig.identitiesURL).remember(name: "Backup", uuid: "U1")
        let onDisk = rig.folder("/Volumes/Backup/in")
        rig.file.set(text: rig.yaml([onDisk]))
        rig.listing.set([vol("Backup", "OBCY")])
        await rig.host.start()
        #expect(rig.spy.builds.isEmpty)
        #expect(await rig.host.status().folders[onDisk.id] == .unavailable("dysk niezamontowany: Backup"))
        await rig.host.stop()
    }

    @Test func theSameDiskMountedUnderARenamedMountPointIsFollowed() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        _ = try VolumeIdentityStore(url: rig.identitiesURL).remember(name: "Backup", uuid: "U1")
        let onDisk = rig.folder("/Volumes/Backup/in")
        rig.file.set(text: rig.yaml([onDisk]))
        rig.listing.set([vol("Backup 1", "U1")])
        await rig.host.start()
        #expect(rig.spy.builds.last?.map(\.path) == ["/Volumes/Backup 1/in"])
        #expect(rig.spy.builds.last?.first?.id == onDisk.id)                         // tożsamość folderu bez zmian
        await rig.host.stop()
    }
}
