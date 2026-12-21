import AutoMateCore
import AutoMateApp
import Foundation
import Observation

/// Synchronizacja i kopia konfiguracji przez foldery w chmurze (zob. `ConfigSync`). Kopia własnego Maca jest automatyczna po włączeniu,
/// a cudze zmiany tylko proponowane: `apply` to zawsze świadomy krok użytkownika.
@MainActor @Observable
public final class SyncModel {
    public static let shared = SyncModel()

    public struct Peer: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var writtenAt: Date
    }

    public private(set) var isSyncing = false
    public private(set) var lastSync: Date?
    public private(set) var lastError: String?
    public private(set) var peers: [Peer] = []
    public private(set) var proposals: [SyncProposal] = []
    public private(set) var applyMessage: String?

    /// Wołane po przejęciu pliku (np. żeby lista reguł plikowych wczytała nową treść).
    @ObservationIgnored public var onApplied: ((SyncFileName) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let dataDirectory: URL
    @ObservationIgnored private var lastWriteFingerprint: Int?

    public init(defaults: UserDefaults = .standard, dataDirectory: URL = DefaultPaths.configuration.deletingLastPathComponent()) {
        self.defaults = defaults
        self.dataDirectory = dataDirectory
    }

    // MARK: - Ustawienia

    public var isEnabled: Bool {
        get { defaults.bool(forKey: Keys.enabled) }
        set { defaults.set(newValue, forKey: Keys.enabled); if newValue { syncNow() } }
    }

    public var folders: [String] {
        get { defaults.stringArray(forKey: Keys.folders) ?? [] }
        set {
            var seen = Set<String>()
            defaults.set(newValue.filter { !$0.isEmpty && seen.insert($0).inserted }, forKey: Keys.folders)
        }
    }

    /// Foldery reguł plikowych, których ten Mac nie synchronizuje (po id): nie trafiają do chmury, a te z innych Maców nie są przejmowane.
    /// Ustawienie lokalne (nie leży w `file-rules.yaml`, bo ten plik jest synchronizowany).
    public var excludedFolders: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Keys.excludedFolders) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString).sorted(), forKey: Keys.excludedFolders) }
    }

    /// Foldery znane temu Macowi i innym (lokalny plik + ostatnie snapshoty innych Maców), do przełączników w Ustawieniach.
    public private(set) var knownFolders: [ConfigSync.KnownFolder] = []

    public func setFolderSynced(_ id: UUID, _ synced: Bool) {
        var excluded = excludedFolders
        if synced { excluded.remove(id) } else { excluded.insert(id) }
        guard excluded != excludedFolders else { return }
        excludedFolders = excluded
        lastWriteFingerprint = nil                                                      // plik wychodzący się zmienił: zapisz od nowa
        syncNow()
    }

    public var deviceName: String {
        get { defaults.string(forKey: Keys.deviceName) ?? "" }
        set { defaults.set(newValue, forKey: Keys.deviceName) }
    }

    public var effectiveDeviceName: String { deviceName.isEmpty ? (Host.current().localizedName ?? "Mac") : deviceName }

    public var deviceID: String {
        if let id = defaults.string(forKey: Keys.deviceID), !id.isEmpty { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Keys.deviceID)
        return id
    }

    public func setFolder(_ path: String, on: Bool) {
        folders = folders.filter { $0 != path } + (on ? [path] : [])
        if on { syncNow() }
    }

    /// Foldery chmurowe obecne na tym Macu (iCloud Drive i konta w `~/Library/CloudStorage`), wykrywane w czasie działania.
    public static func clouds() -> [(title: String, path: String)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var out: [(String, String)] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path
        if FileManager.default.fileExists(atPath: icloud) { out.append(("iCloud Drive", icloud)) }
        let storage = home.appendingPathComponent("Library/CloudStorage")
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: storage.path)) ?? []).sorted() {
            let providers = [("OneDrive", "OneDrive"), ("Dropbox", "Dropbox"), ("GoogleDrive", "Google Drive"), ("Box", "Box")]
            for (prefix, title) in providers where name == prefix || name.hasPrefix(prefix + "-") {
                let account = name.dropFirst(prefix.count).drop { $0 == "-" }
                out.append((account.isEmpty ? title : "\(title) (\(account))", storage.appendingPathComponent(name).path))
            }
        }
        return out
    }

    // MARK: - Synchronizacja

    /// Zapisuje własny snapshot (tylko gdy zawartość się zmieniła) i czyta cudze. Nic nie nadpisuje lokalnie.
    public func syncNow() {
        guard isEnabled, !isSyncing, !folders.isEmpty else { return }
        isSyncing = true
        let me = deviceID, name = effectiveDeviceName, dir = dataDirectory, excluded = excludedFolders
        let folderURLs = folders.map { URL(fileURLWithPath: $0) }
        let previous = lastWriteFingerprint
        Task {
            let outcome = await Task.detached(priority: .utility) { () -> (peers: [SyncSnapshot], error: String?, fingerprint: Int) in
                var local = SyncFolderIO.localFiles(in: dir)
                if var rules = local[.fileRules] {                                       // wyłączone foldery nie wychodzą do chmury
                    if let text = ConfigSync.withoutFolders(rules.text, ids: excluded) {
                        rules.text = text
                        local[.fileRules] = rules
                    } else {
                        local[.fileRules] = nil
                    }
                }
                let files = Dictionary(uniqueKeysWithValues: local.map { ($0.key.rawValue, $0.value) })
                var hasher = Hasher()
                for key in files.keys.sorted() { hasher.combine(key); hasher.combine(files[key]?.text) }
                let fingerprint = hasher.finalize()
                var errors: [String] = []
                var peers: [SyncSnapshot] = []
                for folder in folderURLs {
                    if fingerprint != previous {
                        do { try SyncFolderIO.write(SyncSnapshot(deviceID: me, deviceName: name, writtenAt: Date(), files: files), to: folder) }
                        catch { errors.append("\(folder.lastPathComponent): \(error.localizedDescription)") }
                    }
                    peers += SyncFolderIO.readPeers(in: folder, excluding: me)
                }
                return (peers, errors.first, fingerprint)
            }.value
            let newest = ConfigSync.newestPerDevice(outcome.peers)
            lastWriteFingerprint = outcome.error == nil ? outcome.fingerprint : nil
            peers = newest.map { Peer(id: $0.deviceID, name: $0.deviceName, writtenAt: $0.writtenAt) }
            let localNow = SyncFolderIO.localFiles(in: dir)
            proposals = ConfigSync.proposals(local: localNow, peers: newest, me: me, excludedFolders: excluded)
            knownFolders = ConfigSync.knownFolders(localText: localNow[.fileRules]?.text, peers: newest.filter { $0.deviceID != me })
            lastError = outcome.error
            lastSync = Date()
            isSyncing = false
        }
    }

    /// Bieżąca lokalna treść pliku konfiguracji (do porównania w oknie potwierdzenia).
    public func localText(_ file: SyncFileName) -> String? {
        try? String(contentsOf: dataDirectory.appendingPathComponent(file.rawValue), encoding: .utf8)
    }

    /// Przejęcie pliku z innego Maca: waliduje, zapisuje z kopią `.bak`; demon przeładuje plik sam (obserwator katalogu).
    public func apply(_ proposal: SyncProposal) {
        do {
            try SyncFolderIO.apply(proposal, in: dataDirectory, excludedFolders: excludedFolders)
            applyMessage = L("Przejęto \(proposal.file.rawValue) z „\(proposal.deviceName)”. Poprzednia wersja: \(proposal.file.rawValue).bak.")
            proposals.removeAll { $0.id == proposal.id }
            onApplied?(proposal.file)
            lastWriteFingerprint = nil
            syncNow()
        } catch {
            applyMessage = L("Nie przejęto \(proposal.file.rawValue): \(error.localizedDescription)")
        }
    }

    private enum Keys {
        static let enabled = "syncEnabled"
        static let folders = "syncFolders"
        static let deviceName = "syncDeviceName"
        static let deviceID = "syncDeviceID"
        static let excludedFolders = "syncExcludedFolders"
    }
}
