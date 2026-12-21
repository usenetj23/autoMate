import Foundation
import AutoMateCore
import AutoMateSources

/// Co silnik wie o obserwowanym folderze.
public enum FolderStatus: Equatable, Sendable {
    case watching
    /// Folder nie istnieje albo nie da się go obserwować (odmontowany dysk, chmura): to status źródła, nie błąd i nie powód
    /// do kasowania reguł. Pozostałe foldery działają dalej.
    case unavailable(String)
}

/// Przebieg reguł dla jednego pliku, o którym warto powiedzieć (coś pasowało albo coś się nie udało).
public struct FileRuleEngineEvent: Equatable, Sendable {
    public var folderID: UUID
    public var result: RuleRunResult
    /// Podgląd: nic nie zmieniono, wpisy w dzienniku mają status „zaplanowano”.
    public var dryRun: Bool
}

/// Silnik reguł plikowych: obserwuje foldery (FSEvents przez `FolderWatching`), czeka, aż pliki przestaną się zmieniać, przepuszcza
/// je przez `FileRuleProcessor` i trzyma **jeden timer** (`DeadlineTimer`) na najbliższą chwilę, w której coś się samo zmieni:
/// koniec czekania na stabilizację albo przejście warunku wiekowego. Bez odpytywania folderów.
///
/// Zasady: nowy folder w trybie podglądu (`previewOnly`) tylko planuje i loguje, a ten sam, niezmieniony plik nie jest planowany
/// drugi raz; wynik akcji własnej (ścieżka docelowa zapisana jako `is_output`) nie uruchamia reguł, dopóki plik się nie zmieni
/// (inaczej reguły w dwóch folderach przerzucałyby plik w kółko); folder, którego nie ma, to status, nie błąd.
///
/// Cała praca idzie jedną serializowaną kolejką, więc zdarzenia, timer i „Uruchom teraz” nie wyprzedzają się nawzajem.
public final class FileRuleEngine: @unchecked Sendable {
    private struct Wait { var folderID: UUID; var due: Date }

    /// Plik zmodyfikowany dawniej niż tyle sekund temu uznajemy za spokojny bez czekania (przy starcie nie chcemy czekać sekundy
    /// na każdy z tysiąca starych plików).
    public static let recentWindow: TimeInterval = 10

    private let processor: FileRuleProcessor
    private let attributes: any FileAttributeReading
    private let operations: any FileOperating
    private let history: FileHistoryStore
    private let watcher: any FolderWatching
    private let settler: FileSettler
    private let now: @Sendable () -> Date
    private let onResult: @Sendable (FileRuleEngineEvent) -> Void
    private let queue = DispatchQueue(label: "pl.automate.filerules")

    private let lock = NSLock()
    private var folders: [WatchedFolder]
    private var statuses: [UUID: FolderStatus] = [:]
    private var watches: [UUID: any FolderWatch] = [:]
    private var settling: [String: Wait] = [:]
    private var aging: [String: Wait] = [:]
    private var previewed: [String: FileFingerprint] = [:]
    private var running = false
    private var timer: DeadlineTimer?

    public init(
        folders: [WatchedFolder], processor: FileRuleProcessor, attributes: any FileAttributeReading = SystemFileAttributes(),
        operations: any FileOperating = LiveFileOperations(), history: FileHistoryStore, watcher: any FolderWatching,
        environment: any TimeEnvironmentProviding, clock: any Clock<Duration> = ContinuousClock(), settler: FileSettler = FileSettler(),
        now: @escaping @Sendable () -> Date = { Date() }, onResult: @escaping @Sendable (FileRuleEngineEvent) -> Void = { _ in }
    ) {
        self.folders = folders
        self.processor = processor
        self.attributes = attributes
        self.operations = operations
        self.history = history
        self.watcher = watcher
        self.settler = settler
        self.now = now
        self.onResult = onResult
        self.timer = DeadlineTimer(clock: clock, now: now, environment: environment, onDue: { [weak self] in
            self?.queue.async { self?.processDue() }
        })
    }

    // MARK: - API

    public var folderStatuses: [UUID: FolderStatus] { lock.withLock { statuses } }

    /// Termin, na który czeka timer (do testów i diagnostyki); `nil`, gdy nic nie czeka.
    public var nextWake: Date? { timer?.currentDeadline }

    /// Zakłada obserwatory włączonych folderów synchronicznie (po powrocie statusy i obserwacja są gotowe), a pełny skan każdego z nich
    /// robi w kolejce, żeby długi skan nie blokował wołającego.
    public func start() {
        let began: Bool = queue.sync { [self] in
            guard !lock.withLock({ running }) else { return false }
            lock.withLock { running = true }
            timer?.start()
            for folder in activeFolders { watch(folder) }
            return true
        }
        guard began else { return }
        queue.async { [self] in
            guard lock.withLock({ running }) else { return }
            for folder in activeFolders where folderStatuses[folder.id] == .watching { _ = scan(folder, immediate: false, explicitDryRun: nil) }
            rearm()
        }
    }

    /// Zatrzymuje wszystko synchronicznie: po powrocie żadne zdarzenie ani czekanie nie uruchomi już reguł.
    public func stop() {
        queue.sync { [self] in
            let old: [any FolderWatch] = lock.withLock {
                running = false
                defer { watches = [:]; statuses = [:]; settling = [:]; aging = [:] }
                return Array(watches.values)
            }
            old.forEach { $0.cancel() }
            timer?.setDeadline(nil)
            timer?.stop()
            settler.removeAll()
        }
    }

    /// Pełny skan wszystkich włączonych folderów (np. po wybudzeniu z uśpienia albo po podłączeniu dysku).
    public func rescanAll() {
        queue.async { [self] in
            guard lock.withLock({ running }) else { return }
            for folder in activeFolders where folderStatuses[folder.id] == .watching { _ = scan(folder, immediate: false, explicitDryRun: nil) }
            rearm()
        }
    }

    /// Ponawia obserwację folderów ze statusem „niedostępny” (np. dysk został odmontowany). Zdrowe foldery są pomijane —
    /// żadnego drugiego `watcher.watch`. Działa tylko przy pracującym silniku.
    public func retryUnavailable() {
        queue.async { [self] in
            guard lock.withLock({ running }) else { return }
            for folder in activeFolders {
                guard case .unavailable = folderStatuses[folder.id] else { continue }
                watch(folder)
                if folderStatuses[folder.id] == .watching { _ = scan(folder, immediate: false, explicitDryRun: nil) }
            }
            rearm()
        }
    }

    /// „Uruchom teraz” i podgląd na życzenie: od razu, bez czekania na stabilizację, także gdy folder jest wstrzymany.
    public func runNow(folderID: UUID, dryRun: Bool) -> [RuleRunResult] {
        queue.sync { [self] in
            guard let folder = lock.withLock({ folders.first { $0.id == folderID } }) else { return [] }
            let results = scan(folder, immediate: true, explicitDryRun: dryRun)
            rearm()
            return results
        }
    }

    /// Wskazane pliki (jawne wywołanie, np. akcja Skrótów): na kolejce silnika, więc nie równolegle ze skanem, i z tymi samymi
    /// kontrolami co skan — folder musi być włączony, plik musi leżeć w jego zasięgu (głębokość), niegotowy plik (pobierany,
    /// pusty z sąsiednim `.part`) jest pomijany. Pliki poza folderem nie wracają w wyniku.
    public func process(paths: [String], folderID: UUID, dryRun: Bool) -> [RuleRunResult] {
        queue.sync { [self] in
            guard let folder = lock.withLock({ folders.first { $0.id == folderID && $0.enabled } }) else { return [] }
            var reserved = Set<String>()
            let results = paths.filter { UndoCoordinator.covers(folder, path: $0) }.compactMap {
                evaluate($0, in: folder, immediate: true, explicitDryRun: dryRun, reserved: &reserved)
            }
            rearm()
            return results
        }
    }

    /// Czeka, aż skończy się praca już zakolejkowana (testy i zamykanie).
    public func drain() { queue.sync {} }

    /// Przetwarza wpisy, których termin minął. Woła je `DeadlineTimer`; testy z wstrzykniętym zegarem też.
    func processDue() {
        queue.async { [self] in
            guard lock.withLock({ running }) else { return }
            let moment = now()
            let due: [Key] = lock.withLock {
                let ready = (settling.map { Key(path: $0.key, folderID: $0.value.folderID, due: $0.value.due) }
                    + aging.map { Key(path: $0.key, folderID: $0.value.folderID, due: $0.value.due) }).filter { $0.due <= moment }
                for key in ready { settling[key.path] = nil; aging[key.path] = nil }
                // ta sama ścieżka czekała i na stabilizację, i na termin wiekowy: ocena raz, nie dwa razy w jednym przebiegu
                var seen = Set<String>()
                return ready.sorted { $0.path < $1.path }.filter { seen.insert($0.path).inserted }
            }
            var reserved = Set<String>()
            for key in due {
                guard let folder = lock.withLock({ folders.first { $0.id == key.folderID && $0.enabled } }),
                      UndoCoordinator.covers(folder, path: key.path) else { continue }     // plik opuścił ten folder: reguły folderu go nie dotyczą
                _ = evaluate(key.path, in: folder, immediate: false, explicitDryRun: nil, reserved: &reserved)
            }
            rearm()
        }
    }

    // MARK: - Obserwacja

    private struct Key: Hashable { var path: String; var folderID: UUID; var due: Date }

    private var activeFolders: [WatchedFolder] { lock.withLock { folders.filter(\.enabled) } }

    /// Powód niedostępności: folder na odmontowanym wolumenie ma własny komunikat — przyczyną jest dysk, nie sama ścieżka.
    private func missingFolderReason(_ path: String) -> String {
        guard let disk = volumeDiskName(in: path) else { return L("folder nie istnieje") }
        guard FileManager.default.fileExists(atPath: "/Volumes/\(disk)") else { return L("dysk niezamontowany: \(disk)") }
        return L("folder nie istnieje")
    }

    private func watch(_ folder: WatchedFolder) {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            setStatus(.unavailable(missingFolderReason(folder.path)), folder.id)
            return
        }
        // Folder chroniony (Pulpit, Dokumenty, Pobrane…) bez Pełnego dostępu do dysku wygląda na pusty albo zgłasza błąd odczytu:
        // to ma być widoczny status, a nie ciche „nic nie pasuje”.
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else {
            setStatus(.unavailable(L("brak dostępu do folderu: nadaj autoMate „Pełny dostęp do dysku” w Ustawieniach systemowych (Prywatność i ochrona)")), folder.id)
            return
        }
        do {
            let handle = try watcher.watch(path: folder.path) { [weak self] changes in
                self?.queue.async { self?.handle(changes.map(\.path), folder.id) }
            }
            lock.withLock { watches[folder.id] = handle }
            setStatus(.watching, folder.id)
        } catch let error as SourceError {
            if case .unavailable(let reason) = error { setStatus(.unavailable(reason), folder.id) } else { setStatus(.unavailable("\(error)"), folder.id) }
        } catch {
            setStatus(.unavailable(error.localizedDescription), folder.id)
        }
    }

    private func setStatus(_ status: FolderStatus, _ id: UUID) { lock.withLock { statuses[id] = status } }

    private func handle(_ paths: [String], _ folderID: UUID) {
        guard lock.withLock({ running }), let folder = lock.withLock({ folders.first { $0.id == folderID && $0.enabled } }) else { return }
        // Zmiana o ścieżce samego folderu = system zgubił zdarzenia (przepełnienie, zmiana nad folderem): przegląd całości.
        let roots: Set<String> = [folder.path, FolderTarget.realPath(folder.path)]
        if paths.contains(where: roots.contains) {
            _ = scan(folder, immediate: false, explicitDryRun: nil)
            rearm()
            return
        }
        var reserved = Set<String>()
        for path in Set(paths) where UndoCoordinator.covers(folder, path: path) {
            _ = evaluate(path, in: folder, immediate: false, explicitDryRun: nil, reserved: &reserved)
        }
        rearm()
    }

    // MARK: - Skan i ocena

    private func scan(_ folder: WatchedFolder, immediate: Bool, explicitDryRun: Bool?) -> [RuleRunResult] {
        var reserved = Set<String>()
        return SystemFileFilter.items(in: folder.path, depthLimit: folder.recursionDepth, attributes: attributes).compactMap {
            evaluate($0, in: folder, immediate: immediate, explicitDryRun: explicitDryRun, reserved: &reserved)
        }
    }

    private func evaluate(
        _ path: String, in folder: WatchedFolder, immediate: Bool, explicitDryRun: Bool?, reserved: inout Set<String>
    ) -> RuleRunResult? {
        guard SystemFileFilter.classify(name: (path as NSString).lastPathComponent) == .process,
              let snapshot = try? attributes.read(path: path) else {
            forget(path)
            return nil
        }
        let fingerprint = FileFingerprint(snapshot: snapshot)
        let moment = now()
        if skipsAsOwnOutput(path, fingerprint, folder) { return nil }

        let dryRun = explicitDryRun ?? folder.previewOnly
        if explicitDryRun == nil, dryRun, lock.withLock({ previewed[path] }) == fingerprint { return nil }

        // Gotowość (rozszerzenie pobierania, data 1946, pusty plik z sąsiednim `.part`) sprawdzamy ZAWSZE, także dla starych plików i
        // przy jawnym uruchomieniu: pusty plik zastępczy przeglądarki nie może zostać przeniesiony jako gotowy.
        let directory = (path as NSString).deletingLastPathComponent
        let siblingExists: (String) -> Bool = { [operations] in operations.exists((directory as NSString).appendingPathComponent($0)) }
        let notReady: Bool = { if case .notReady = FileReadiness.assess(snapshot, now: moment, siblingExists: siblingExists) { return true } else { return false } }()
        if notReady, immediate { return nil }
        let stats = snapshot.isDirectory ? directoryStats(path) : nil
        let lastChange = max(snapshot.dateModified ?? .distantPast, stats?.newest ?? .distantPast)
        if notReady || (!immediate && moment.timeIntervalSince(lastChange) < Self.recentWindow) {
            let content = stats?.fingerprint
            if case .wait(let until, _) = settler.check(snapshot, directoryContent: content, now: moment, siblingExists: siblingExists) {
                lock.withLock { settling[path] = Wait(folderID: folder.id, due: until) }
                return nil
            }
        }
        lock.withLock { settling[path] = nil }

        let result = processor.process(path: path, in: folder, dryRun: dryRun, reserved: &reserved, force: immediate && explicitDryRun != nil)
        lock.withLock {
            aging[path] = nil
            // termin wiekowy tylko dla pliku, który nadal leży w tym folderze (inaczej reguły folderu dotknęłyby pliku po jego wyjściu)
            if let final = result.finalPath, let deadline = result.agingDeadline, UndoCoordinator.covers(folder, path: final) {
                aging[final] = Wait(folderID: folder.id, due: deadline)
            }
            if dryRun { previewed[path] = fingerprint }
        }
        if !dryRun, result.finalPath == path {
            try? history.remember(PathRecord(path: path, folderID: folder.id, fingerprint: fingerprint, identity: operations.identity(of: path), isOutput: false, lastSeen: moment))
        }
        if !result.matched.isEmpty || result.failed { onResult(FileRuleEngineEvent(folderID: folder.id, result: result, dryRun: dryRun)) }
        return result
    }

    /// Wynik własnej akcji (przeniesienie, kopia, zmiana nazwy) nie uruchamia reguł, dopóki plik się nie zmieni. Pierwsze spotkanie
    /// zapamiętuje jego odcisk; zmiana odcisku oznacza, że ktoś plik edytował, i wtedy reguły działają jak zwykle.
    private func skipsAsOwnOutput(_ path: String, _ fingerprint: FileFingerprint, _ folder: WatchedFolder) -> Bool {
        guard let record = (try? history.pathRecord(path)) ?? nil, record.isOutput else { return false }
        // Plik, który akcja przeniosła do INNEGO obserwowanego folderu, ma dostać reguły tego folderu (jak w Hazelu: „Downloads → DMGs → Open”).
        // Pętle zatrzymuje „reguła raz na plik”, więc pomijamy tylko wynik zapisany przez ten sam folder.
        guard record.folderID == folder.id else { return false }
        if record.fingerprint == fingerprint { return true }
        guard record.fingerprint == nil else { return false }
        var seen = record
        seen.fingerprint = fingerprint
        try? history.remember(seen)
        return true
    }

    /// Folder „spokojny” to taki, w którym nic (także głęboko) nie rośnie ani się nie zmienia: odcisk liczy rekurencyjnie liczbę wpisów,
    /// sumę rozmiarów i najnowszą datę modyfikacji (do 5000 wpisów, potem zostaje to, co zliczono). Samo liczenie elementów najwyższego
    /// poziomu nie widziało kopiowania dużego pliku do wnętrza.
    private func directoryStats(_ path: String) -> (fingerprint: FileFingerprint, newest: Date) {
        var count = 0
        var bytes: Int64 = 0
        var newest = Date.distantPast
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        if let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) {
            for case let url as URL in walker {
                count += 1
                let values = try? url.resourceValues(forKeys: Set(keys))
                bytes += Int64(values?.fileSize ?? 0)
                if let date = values?.contentModificationDate, date > newest { newest = date }
                if count >= 5_000 { break }
            }
        }
        let micros = newest == .distantPast ? 0 : Int64(newest.timeIntervalSince1970 * 1_000_000)
        return (FileFingerprint(size: bytes, modifiedMicroseconds: micros, entries: count), newest)
    }

    private func forget(_ path: String) {
        settler.forget(path)
        lock.withLock { settling[path] = nil; aging[path] = nil; previewed[path] = nil }
    }

    /// Jeden timer na najbliższą chwilę ze wszystkich czekających wpisów.
    private func rearm() {
        let next = lock.withLock { (settling.values.map(\.due) + aging.values.map(\.due)).min() }
        timer?.setDeadline(next)
    }
}
