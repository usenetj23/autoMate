import AutoMateFiles
import AutoMateSources
import Foundation

/// Cykl życia silnika reguł plikowych w demonie (jak `DaemonHost` dla pozostałych silników): wczytanie `file-rules.yaml`,
/// przeładowanie z zachowaniem ostatniej dobrej wersji, pauza, obsługa dysków wymiennych i „Uruchom teraz”.
///
/// Zasady: błędny plik nie zatrzymuje działającego silnika (zostaje poprzednia wersja i komunikat); identyczna treść nie restartuje
/// silnika; folder na odmontowanym albo **obcym** dysku nie jest przekazywany silnikowi (nigdy nie uruchamiamy reguł na dysku,
/// którego nie rozpoznajemy po UUID); folder na dysku zamontowanym pod zmienioną nazwą (`Dysk 1`) idzie pod nową ścieżką.
/// Wszystkie operacje są synchroniczne (bez `await`), więc actor nie przeplata ich między sobą.
public actor FileRuleHost {
    public struct Status: Equatable, Sendable {
        /// Błąd ostatniego wczytania pliku; `nil`, gdy plik jest dobry albo go nie ma.
        public var error: String?
        public var folders: [UUID: FolderStatus]

        public init(error: String? = nil, folders: [UUID: FolderStatus] = [:]) {
            self.error = error
            self.folders = folders
        }
    }

    public typealias EngineFactory = @Sendable (_ folders: [WatchedFolder]) -> FileRuleEngine

    private let read: @Sendable () -> FileRead
    private let makeEngine: EngineFactory
    private let listing: any VolumeListing
    private let identities: VolumeIdentityStore

    private var ruleSet = FileRuleSet()
    private var loadedText: String?
    private var engine: FileRuleEngine?
    private var volumeStatuses: [UUID: FolderStatus] = [:]
    private var lastError: String?
    private var paused = false
    private var running = false

    public init(
        read: @escaping @Sendable () -> FileRead, makeEngine: @escaping EngineFactory,
        listing: any VolumeListing = SystemVolumeListing(), identities: VolumeIdentityStore
    ) {
        self.read = read
        self.makeEngine = makeEngine
        self.listing = listing
        self.identities = identities
    }

    // MARK: - API

    /// Wczytuje plik i, o ile nie ma pauzy, zaczyna obserwować foldery.
    public func start() {
        running = true
        load(force: true)
    }

    /// Ponowne wczytanie pliku (zmiana pliku, SIGHUP). Błąd zostawia działającą wersję.
    public func reload() {
        guard running else { return }
        load(force: false)
    }

    public func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        guard running else { return }
        if value { stopEngine() } else { rebuild() }
    }

    public func stop() {
        running = false
        stopEngine()
    }

    /// Podłączono albo odłączono dysk: foldery na dyskach są rozstrzygane od nowa.
    public func volumesChanged() {
        guard running, !paused else { return }
        rebuild()
    }

    /// Po wybudzeniu: pełny skan i ponowienie niedostępnych folderów.
    public func wake() {
        guard running, !paused else { return }
        // w czasie uśpienia dysk mógł zostać podmieniony na obcy o tej samej nazwie: jeśli zestaw woluminów się zmienił, foldery na dyskach
        // są rozstrzygane od nowa, zanim cokolwiek zostanie przeskanowane
        let signature = Self.volumeSignature(listing.mountedVolumes())
        if signature != mountedSignature { return rebuild() }
        guard let engine else { return }
        engine.retryUnavailable()
        engine.rescanAll()
    }

    private var mountedSignature: [String] = []

    static func volumeSignature(_ volumes: [MountedVolume]) -> [String] {
        volumes.filter { $0.mountPoint.hasPrefix("/Volumes/") }.map { "\($0.mountPoint)|\($0.uuid ?? "-")" }.sorted()
    }

    /// „Uruchom teraz” i podgląd na życzenie; działa także przy pauzie i bez wystartowanego silnika.
    public func runNow(folderID: UUID, dryRun: Bool) -> [RuleRunResult] {
        guard let folder = resolvedFolders().folders.first(where: { $0.id == folderID }) else { return [] }
        let target = engine ?? makeEngine([folder])
        // tryb podglądu folderu rozstrzyga host z zestawu, który faktycznie wczytał (nie kopia GUI, która mogła się zestarzeć)
        return target.runNow(folderID: folderID, dryRun: dryRun || folder.previewOnly)
    }

    /// Wskazane pliki folderu (akcja Skrótów). Działający silnik przetwarza je na swojej kolejce (bez wyścigu ze skanem); bez
    /// silnika (pauza, host niewystartowany) powstaje jednorazowy silnik dla tego folderu. Pauzę rozstrzyga wywołujący.
    public func process(paths: [String], in folder: WatchedFolder, dryRun: Bool) -> [RuleRunResult] {
        let resolved = resolvedFolders().folders.first { $0.id == folder.id } ?? folder
        let target = engine ?? makeEngine([resolved])
        return target.process(paths: paths, folderID: folder.id, dryRun: dryRun || resolved.previewOnly)
    }

    /// Test jednej reguły: podgląd (bez zmian) na kopii folderu z samą tą regułą, niezależnie od stanu silnika, pauzy i reguł wyżej.
    public func previewRule(in folder: WatchedFolder) -> [RuleRunResult] {
        makeEngine([folder]).runNow(folderID: folder.id, dryRun: true)
    }

    public func status() -> Status {
        var folders = volumeStatuses
        for (id, state) in engine?.folderStatuses ?? [:] { folders[id] = state }
        return Status(error: lastError, folders: folders)
    }

    public func rules() -> FileRuleSet { ruleSet }

    // MARK: - Wczytanie

    private func load(force: Bool) {
        let file = read()
        if let problem = file.error {
            lastError = problem
            return
        }
        let text = file.text
        if !force, text == loadedText {
            lastError = nil                         // plik znów czytelny, a treść ta sama co w działającej wersji
            return
        }
        do {
            let parsed = try text.map { try FileRuleFile.parse(yaml: $0) } ?? FileRuleSet()
            lastError = nil
            loadedText = text
            ruleSet = parsed
            rebuild()
        } catch {
            lastError = "\(error)"
        }
    }

    private func rebuild() {
        stopEngine()
        guard running, !paused else { return }
        mountedSignature = Self.volumeSignature(listing.mountedVolumes())
        let resolved = resolvedFolders()
        volumeStatuses = Dictionary(uniqueKeysWithValues: resolved.unavailable.compactMap { id, reason in
            ruleSet.folders.first { $0.id == id }?.enabled == true ? (id, FolderStatus.unavailable(reason)) : nil
        })
        guard resolved.folders.contains(where: \.enabled) else { return }
        let new = makeEngine(resolved.folders)
        engine = new
        new.start()
    }

    private func stopEngine() {
        engine?.stop()
        engine = nil
    }

    // MARK: - Dyski

    /// Foldery dla silnika; te na dyskach niedostępnych zostają poza nim (status w `volumeStatuses`).
    private func resolvedFolders() -> VolumeFolders {
        VolumeFolders.resolve(ruleSet.folders, listing: listing, identities: identities)
    }
}
