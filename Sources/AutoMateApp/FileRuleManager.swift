import AutoMateFiles
import Foundation

public struct LoadedFileRules: Equatable, Sendable {
    public var set: FileRuleSet
    /// Powód, dla którego plik nie został wczytany (zepsuty albo niebezpieczny); zestaw jest wtedy pusty, a zapis z GUI wstrzymany.
    public var error: String?

    public init(set: FileRuleSet, error: String? = nil) {
        self.set = set
        self.error = error
    }
}

public struct FileRunOutcome: Sendable {
    public var results: [RuleRunResult]
    /// `false`: folder jest w trybie podglądu, więc nic nie zmieniono (to był tylko podgląd).
    public var executed: Bool

    public init(results: [RuleRunResult], executed: Bool) {
        self.results = results
        self.executed = executed
    }
}

/// Jedno API reguł plikowych dla GUI: plik reguł, host (silnik), dziennik i cofanie. Zapis zawsze przechodzi walidację i
/// `parse(encode(x))` w `FileRuleStore`, a po zapisie host przeładowuje się z pliku (ostatnia dobra wersja zostaje przy błędzie).
public final class FileRuleManager: @unchecked Sendable {
    private let store: FileRuleStore
    private let host: FileRuleHost
    private let history: FileHistoryStore
    private let operations: any FileOperating
    private let lock = NSLock()
    private let saves = AsyncMutex()
    private var folders: [WatchedFolder] = []
    private var _userPaused = UserDefaults.standard.bool(forKey: "filesPaused")
    private var _appPaused = false

    public init(store: FileRuleStore, host: FileRuleHost, history: FileHistoryStore, operations: any FileOperating = LiveFileOperations()) {
        self.store = store
        self.host = host
        self.history = history
        self.operations = operations
    }

    // MARK: - Reguły

    public func load() -> LoadedFileRules {
        do {
            let set = try store.load()
            remember(set)
            return LoadedFileRules(set: set, error: nil)
        } catch {
            return LoadedFileRules(set: FileRuleSet(), error: "\(error)")
        }
    }

    /// Błąd walidacji albo zapisu rzuca bez dotykania pliku i silnika.
    public func save(_ set: FileRuleSet) async throws {
        // zapis i przeładowanie silnika idą po kolei: dwa równoległe zapisy mogłyby zostawić w pliku inną wersję niż w silniku
        try await saves.run {
            try store.save(set)
            remember(set)
            await host.reload()
        }
    }

    private func remember(_ set: FileRuleSet) { lock.withLock { folders = set.folders } }
    private var currentFolders: [WatchedFolder] { lock.withLock { folders } }

    // MARK: - Silnik

    public func startHost() async { await host.start() }
    public func stopHost() async { await host.stop() }
    public func status() async -> FileRuleHost.Status { await host.status() }

    /// Podgląd: co by się stało (niczego nie zmienia).
    public func plan(folderID: UUID) async -> [RuleRunResult] {
        await host.runNow(folderID: folderID, dryRun: true)
    }

    /// Test jednej reguły na plikach folderu: podgląd, który ocenia tylko tę regułę (bez „pierwsza pasująca wygrywa” z regułami wyżej).
    public func planRule(folderID: UUID, ruleID: UUID) async -> [RuleRunResult] {
        guard var folder = currentFolders.first(where: { $0.id == folderID }), var rule = folder.rules.first(where: { $0.id == ruleID }),
              !rule.isBlocked else { return [] }
        rule.enabled = true
        rule.continueMatching = false
        folder.rules = [rule]
        folder.previewOnly = true
        return await host.previewRule(in: folder)
    }

    // MARK: - Pauza reguł plikowych

    private static let pausedKey = "filesPaused"
    private var userPaused: Bool {
        get { lock.withLock { _userPaused } }
        set { lock.withLock { _userPaused = newValue } }
    }
    private var appPaused: Bool {
        get { lock.withLock { _appPaused } }
        set { lock.withLock { _appPaused = newValue } }
    }

    /// Pauza reguł plikowych z paska narzędzi (pamiętana między uruchomieniami); niezależna od pauzy całej aplikacji.
    public var isFilesPaused: Bool { userPaused }

    public func setFilesPaused(_ paused: Bool) async {
        userPaused = paused
        UserDefaults.standard.set(paused, forKey: Self.pausedKey)
        await host.setPaused(paused || appPaused)
    }

    /// Pauza całej aplikacji (menu paska); silnik plików stoi, gdy wstrzymana jest aplikacja **albo** same reguły plikowe.
    public func setAppPaused(_ paused: Bool) async {
        appPaused = paused
        await host.setPaused(paused || userPaused)
    }

    /// „Uruchom teraz”. Folder w trybie podglądu jest tylko podglądany (`executed == false`).
    public func run(folderID: UUID) async -> FileRunOutcome {
        let preview = currentFolders.first { $0.id == folderID }?.previewOnly ?? true
        return FileRunOutcome(results: await host.runNow(folderID: folderID, dryRun: preview), executed: !preview)
    }

    /// Przetwarza wskazane pliki regułami folderu (jawne wywołanie, np. ze Skrótów): wymusza ponowne dopasowanie jak „Uruchom teraz”.
    /// Folder w trybie podglądu jest tylko podglądany. Pliki spoza folderu (głębiej niż jego głębokość) są pomijane i nie wracają w wyniku.
    public func process(paths: [String], folderID: UUID, preview: Bool) -> (results: [RuleRunResult], executed: Bool) {
        guard let folder = currentFolders.first(where: { $0.id == folderID }) else { return ([], false) }
        let dryRun = preview || folder.previewOnly
        let processor = FileRuleProcessor(operations: operations, history: history)
        var reserved = Set<String>()
        let batch = UUID()
        let results = paths.map { processor.process(path: $0, in: folder, dryRun: dryRun, reserved: &reserved, batchID: batch, force: true) }
        return (results, !dryRun)
    }

    /// Folder obejmujący plik (najgłębiej dopasowany) albo `nil`.
    public func folderCovering(path: String) -> WatchedFolder? {
        let parent = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        return currentFolders.filter { $0.enabled }.filter { folder in
            let root = ((folder.path as NSString).expandingTildeInPath as NSString).standardizingPath
            if parent == root { return true }
            guard parent.hasPrefix(root + "/") else { return false }                // „/x/in” nie obejmuje „/x/inne”
            return parent.dropFirst(root.count + 1).split(separator: "/").count <= folder.recursionDepth
        }.max { $0.path.count < $1.path.count }
    }

    public var folderList: [WatchedFolder] { currentFolders }

    // MARK: - Dziennik i cofanie

    /// Dziennik sprawdzeń reguł folderu (które reguły oceniły które pliki i czy pasowały).
    public func checks(folderID: UUID, outcome: RuleCheckOutcome?, limit: Int) throws -> [RuleCheck] {
        try history.checks(folderID: folderID, outcome: outcome, limit: limit)
    }

    @discardableResult
    public func clearChecks(folderID: UUID) throws -> Int { try history.clearChecks(folderID: folderID) }

    public func history(_ filter: HistoryFilter, limit: Int, offset: Int = 0) throws -> [HistoryEntry] {
        try history.entries(filter, limit: limit, offset: offset)
    }

    public func undo(entryID: Int64) -> UndoResult { coordinator.undo(entryID: entryID) }
    public func undoBatch(_ batchID: UUID) -> [UndoResult] { coordinator.undoBatch(batchID) }

    @discardableResult
    public func clearHistory() throws -> Int { try history.clearHistory() }

    private var coordinator: UndoCoordinator {
        UndoCoordinator(operations: operations, history: history, folders: { [weak self] in self?.currentFolders ?? [] })
    }
}
