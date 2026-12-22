import AutoMateCore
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

/// Wynik przetworzenia wskazanych plików (akcja Skrótów).
public struct FileProcessOutcome: Sendable {
    public var results: [RuleRunResult]
    public var executed: Bool
    /// Ile wskazanych plików leży poza zasięgiem folderu (pominięte).
    public var outside: Int
    /// Powód, dla którego nic nie przetworzono (folder wyłączony, pauza); `nil`, gdy przetwarzanie się odbyło.
    public var refusal: String?

    public init(results: [RuleRunResult], executed: Bool, outside: Int, refusal: String?) {
        self.results = results
        self.executed = executed
        self.outside = outside
        self.refusal = refusal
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
    private let defaults: UserDefaults
    private var _userPaused: Bool
    private var _appPaused = false

    public init(store: FileRuleStore, host: FileRuleHost, history: FileHistoryStore, operations: any FileOperating = LiveFileOperations(),
                defaults: UserDefaults = .standard) {
        self.store = store
        self.host = host
        self.history = history
        self.operations = operations
        self.defaults = defaults
        _userPaused = defaults.bool(forKey: Self.pausedKey)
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
        guard let rule = currentFolders.first(where: { $0.id == folderID })?.rules.first(where: { $0.id == ruleID }) else { return [] }
        return await planRule(folderID: folderID, rule: rule)
    }

    /// Test reguły w podanej postaci, także niezapisanej (szkic z formularza, nowa reguła): ocenia to, co użytkownik widzi.
    public func planRule(folderID: UUID, rule draft: FileRule) async -> [RuleRunResult] {
        var rule = draft
        guard var folder = currentFolders.first(where: { $0.id == folderID }), !rule.isBlocked else { return [] }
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
        defaults.set(paused, forKey: Self.pausedKey)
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
    /// Folder w trybie podglądu jest tylko podglądany. Wyłączony folder, pliki spoza zasięgu folderu i niegotowe pliki są pomijane;
    /// przy pauzie (reguł plikowych albo całej aplikacji) Skrót może tylko podglądać.
    public func process(paths: [String], folderID: UUID, preview: Bool) async -> FileProcessOutcome {
        guard let folder = currentFolders.first(where: { $0.id == folderID }), folder.enabled else {
            return FileProcessOutcome(results: [], executed: false, outside: paths.count, refusal: L("Folder jest wyłączony albo nie istnieje."))
        }
        let inside = paths.filter { UndoCoordinator.covers(folder, path: $0) }
        let dryRun = preview || folder.previewOnly
        if !dryRun, userPaused || appPaused {
            return FileProcessOutcome(results: [], executed: false, outside: paths.count - inside.count,
                                      refusal: L("Reguły plikowe są wstrzymane: pliki nie zostały przetworzone."))
        }
        let results = await host.process(paths: inside, in: folder, dryRun: dryRun)
        return FileProcessOutcome(results: results, executed: !dryRun, outside: paths.count - inside.count, refusal: nil)
    }

    /// Folder obejmujący plik (najgłębiej dopasowany) albo `nil`.
    public func folderCovering(path: String) -> WatchedFolder? {
        currentFolders.filter { $0.enabled && UndoCoordinator.covers($0, path: path) }.max { $0.path.count < $1.path.count }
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
