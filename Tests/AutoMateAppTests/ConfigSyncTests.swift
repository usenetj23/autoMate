import AutoMateFiles
import Foundation
import Testing
@testable import AutoMateApp

@Suite struct ConfigSyncTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func snap(_ id: String, at: Double, _ files: [SyncFileName: (String, Double)]) -> SyncSnapshot {
        SyncSnapshot(deviceID: id, deviceName: "Mac \(id)", writtenAt: t0.addingTimeInterval(at),
                     files: Dictionary(uniqueKeysWithValues: files.map { ($0.key.rawValue, SyncedFile(text: $0.value.0, changedAt: t0.addingTimeInterval($0.value.1))) }))
    }
    private let ok: (SyncFileName, String) -> Bool = { _, _ in true }

    @Test func snapshotRoundTripsThroughJSON() throws {
        let s = snap("a", at: 5, [.config: ("rules: []\n", 3)])
        #expect(try SyncSnapshot.decode(s.encoded()) == s)
    }

    @Test func aNewerPeerFileIsProposedAnOlderOrEqualOneIsNot() {
        let local: [SyncFileName: SyncedFile] = [.config: SyncedFile(text: "a", changedAt: t0.addingTimeInterval(10))]
        let newer = snap("b", at: 20, [.config: ("b", 15)])
        #expect(ConfigSync.proposals(local: local, peers: [newer], me: "me", validate: ok).map(\.file) == [.config])
        let older = snap("b", at: 20, [.config: ("b", 5)])
        #expect(ConfigSync.proposals(local: local, peers: [older], me: "me", validate: ok).isEmpty)
        let same = snap("b", at: 20, [.config: ("a", 15)])
        #expect(ConfigSync.proposals(local: local, peers: [same], me: "me", validate: ok).isEmpty)
    }

    @Test func aMissingLocalFileIsProposedAndMyOwnSnapshotIsIgnored() {
        let mine = snap("me", at: 20, [.triggers: ("x", 15)])
        let peer = snap("b", at: 20, [.triggers: ("y", 15)])
        let result = ConfigSync.proposals(local: [:], peers: [mine, peer], me: "me", validate: ok)
        #expect(result.count == 1 && result[0].deviceID == "b" && result[0].localChangedAt == nil)
    }

    @Test func theNewestPeerWinsAndInvalidTextIsNeverProposed() {
        let a = snap("a", at: 20, [.config: ("A", 10)]), b = snap("b", at: 20, [.config: ("B", 30)])
        #expect(ConfigSync.proposals(local: [:], peers: [a, b], me: "me", validate: ok).first?.text == "B")
        #expect(ConfigSync.proposals(local: [:], peers: [b], me: "me", validate: { _, _ in false }).isEmpty)
    }

    @Test func newestPerDeviceKeepsTheLatestFile() {
        let old = snap("a", at: 1, [:]), new = snap("a", at: 9, [:])
        #expect(ConfigSync.newestPerDevice([old, new]).map(\.writtenAt) == [new.writtenAt])
    }

    @Test func importedFileRulesWithCodeAreDisabledAndNewFoldersStartInPreview() throws {
        let script = FileRule(name: "Skrypt", actions: [.runScript(ScriptAction(language: .shell, body: .inline("echo hi")))])
        let plain = FileRule(name: "Zwykła", actions: [.trash])
        let folder = WatchedFolder(path: "/tmp/x", previewOnly: false, rules: [script, plain])
        let text = FileRuleFile.encode(FileRuleSet(folders: [folder]))
        let out = try FileRuleFile.parse(yaml: ConfigSync.sanitized(.fileRules, incoming: text, local: nil))
        #expect(out.folders[0].previewOnly)
        #expect(out.folders[0].rules.first { $0.name == "Skrypt" }?.enabled == false)
        #expect(out.folders[0].rules.first { $0.name == "Zwykła" }?.enabled == true)
    }

    @Test func aRuleIdenticalToTheLocalOneKeepsItsEnabledState() throws {
        let script = FileRule(name: "Skrypt", actions: [.runScript(ScriptAction(language: .shell, body: .inline("echo hi")))])
        let folder = WatchedFolder(path: "/tmp/x", previewOnly: false, rules: [script])
        let text = FileRuleFile.encode(FileRuleSet(folders: [folder]))
        let out = try FileRuleFile.parse(yaml: ConfigSync.sanitized(.fileRules, incoming: text, local: text))
        #expect(out.folders[0].rules[0].enabled && !out.folders[0].previewOnly)
    }

    // Tryb podglądu jest lokalnym ustawieniem Maca: nie wywołuje propozycji i nie jest przejmowany dla znanych folderów.

    @Test func aPeerFileDifferingOnlyInPreviewModeIsNotProposed() {
        let folder = WatchedFolder(path: "/tmp/x", previewOnly: false, rules: [FileRule(name: "R", actions: [.trash])])
        var inPreview = folder
        inPreview.previewOnly = true
        let mine = FileRuleFile.encode(FileRuleSet(folders: [folder]))
        let theirs = FileRuleFile.encode(FileRuleSet(folders: [inPreview]))
        let local: [SyncFileName: SyncedFile] = [.fileRules: SyncedFile(text: mine, changedAt: t0)]
        let peer = snap("p", at: 50, [.fileRules: (theirs, 40)])                       // nowsza data, ta sama treść poza podglądem
        #expect(ConfigSync.proposals(local: local, peers: [peer], me: "me").isEmpty)
    }

    @Test func aRealRuleChangeIsStillProposedEvenIfPreviewDiffers() {
        let folder = WatchedFolder(path: "/tmp/x", previewOnly: false, rules: [FileRule(name: "R", actions: [.trash])])
        var changed = folder
        changed.previewOnly = true
        changed.rules.append(FileRule(name: "Nowa", actions: [.trash]))
        let local: [SyncFileName: SyncedFile] = [.fileRules: SyncedFile(text: FileRuleFile.encode(FileRuleSet(folders: [folder])), changedAt: t0)]
        let peer = snap("p", at: 50, [.fileRules: (FileRuleFile.encode(FileRuleSet(folders: [changed])), 40)])
        #expect(ConfigSync.proposals(local: local, peers: [peer], me: "me").map(\.file) == [.fileRules])
    }

    @Test func aKnownFolderKeepsItsLocalPreviewModeWhenAdopting() throws {
        let rule = FileRule(name: "R", actions: [.trash])
        let id = UUID()
        let mine = WatchedFolder(id: id, path: "/tmp/x", previewOnly: false, rules: [])
        let theirs = WatchedFolder(id: id, path: "/tmp/x", previewOnly: true, rules: [rule])
        let out = try FileRuleFile.parse(yaml: ConfigSync.sanitized(
            .fileRules, incoming: FileRuleFile.encode(FileRuleSet(folders: [theirs])), local: FileRuleFile.encode(FileRuleSet(folders: [mine]))))
        #expect(!out.folders[0].previewOnly && out.folders[0].rules.count == 1)
    }

    // Foldery wyłączone z synchronizacji (per Mac, po id): nie wychodzą do chmury, nie są przejmowane i nie znikają przy przejęciu.

    private func text(_ folders: [WatchedFolder]) -> String { FileRuleFile.encode(FileRuleSet(folders: folders)) }
    private let zwift = WatchedFolder(path: "/tmp/zwift", previewOnly: false, rules: [FileRule(name: "Z", actions: [.trash])])
    private let docs = WatchedFolder(path: "/tmp/docs", previewOnly: false, rules: [FileRule(name: "D", actions: [.trash])])

    @Test func excludedFoldersAreStrippedFromTheOutgoingText() throws {
        let out = try FileRuleFile.parse(yaml: ConfigSync.withoutFolders(text([zwift, docs]), ids: [zwift.id]))
        #expect(out.folders.map(\.id) == [docs.id])
        #expect(ConfigSync.withoutFolders("nie yaml: [", ids: [zwift.id]) == "nie yaml: [")          // nieczytelny plik bez zmian
    }

    @Test func aPeerDifferingOnlyByAnExcludedFolderIsNotProposed() {
        let local: [SyncFileName: SyncedFile] = [.fileRules: SyncedFile(text: text([docs]), changedAt: t0)]
        let peer = snap("p", at: 50, [.fileRules: (text([docs, zwift]), 40)])
        #expect(ConfigSync.proposals(local: local, peers: [peer], me: "me").map(\.file) == [.fileRules])
        #expect(ConfigSync.proposals(local: local, peers: [peer], me: "me", excludedFolders: [zwift.id]).isEmpty)
    }

    @Test func adoptingSkipsExcludedIncomingFoldersAndKeepsLocalExcludedOnes() throws {
        let localOnly = WatchedFolder(path: "/tmp/local-only", previewOnly: false)
        let out = try FileRuleFile.parse(yaml: ConfigSync.sanitized(
            .fileRules, incoming: text([docs, zwift]), local: text([localOnly]), excludedFolders: [zwift.id, localOnly.id]))
        #expect(Set(out.folders.map(\.id)) == [docs.id, localOnly.id])                           // Zwift z Maca obok pominięty, własny zostaje
        #expect(out.folders.first { $0.id == localOnly.id }?.previewOnly == false)
    }

    @Test func foldersWithoutExclusionAreReplacedAsBefore() throws {
        let localOnly = WatchedFolder(path: "/tmp/local-only")
        let out = try FileRuleFile.parse(yaml: ConfigSync.sanitized(.fileRules, incoming: text([docs]), local: text([localOnly])))
        #expect(out.folders.map(\.id) == [docs.id])
    }

    @Test func knownFoldersListsLocalAndPeerFoldersOnce() {
        let peer = snap("p", at: 5, [.fileRules: (text([docs, zwift]), 4)])
        let known = ConfigSync.knownFolders(localText: text([docs]), peers: [peer])
        let ids = Set(known.map(\.id))
        #expect(known.count == 2 && ids == Set([docs.id, zwift.id]))
        let docsLocal = known.first { $0.id == docs.id }?.isLocal
        let zwiftLocal = known.first { $0.id == zwift.id }?.isLocal
        #expect(docsLocal == true && zwiftLocal == false)
    }

    @Test func writeThenReadPeersAndApplyWithBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
        let data = root.appendingPathComponent("data"), cloud = root.appendingPathComponent("cloud")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("rules: []\n".utf8).write(to: data.appendingPathComponent("config.yaml"))
        let remote = snap("b", at: 50, [.config: ("rules: []\n# z innego Maca\n", 40)])
        try SyncFolderIO.write(remote, to: cloud)
        try SyncFolderIO.write(snap("me", at: 60, [:]), to: cloud)
        let peers = SyncFolderIO.readPeers(in: cloud, excluding: "me")
        #expect(peers.map(\.deviceID) == ["b"])
        // lokalny plik jest „starszy” niż zdalny: ustawiamy mu dawną datę
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: data.appendingPathComponent("config.yaml").path)
        let proposals = ConfigSync.proposals(local: SyncFolderIO.localFiles(in: data), peers: peers, me: "me")
        let proposal = try #require(proposals.first)
        try SyncFolderIO.apply(proposal, in: data)
        #expect(try String(contentsOf: data.appendingPathComponent("config.yaml"), encoding: .utf8).contains("z innego Maca"))
        #expect(try String(contentsOf: data.appendingPathComponent("config.yaml.bak"), encoding: .utf8) == "rules: []\n")
        let mode = try FileManager.default.attributesOfItem(atPath: data.appendingPathComponent("config.yaml").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func corruptOrForeignFilesInTheFolderAreSkipped() throws {
        let cloud = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cloud) }
        let dir = SyncFolderIO.syncDirectory(in: cloud)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{nie json".utf8).write(to: dir.appendingPathComponent("zepsuty.json"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("notatki.txt"))
        #expect(SyncFolderIO.readPeers(in: cloud, excluding: "me").isEmpty)
    }
}
