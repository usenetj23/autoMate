import AutoMateCore
import Foundation

/// Wynik próby cofnięcia jednego wpisu.
public struct UndoResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Cofnięte, wpis oznaczony jako `undone`.
        case undone
        /// Cofanie byłoby niebezpieczne albo niemożliwe w tej chwili; nic nie zmieniono, wpis zostaje cofalny.
        case refused
        /// Operacja systemu plików się nie udała.
        case failed
    }

    public var entryID: Int64?
    public var status: Status
    public var message: String?

    public init(entryID: Int64?, status: Status, message: String?) {
        self.entryID = entryID
        self.status = status
        self.message = message
    }
}

/// Cofa akcje z dziennika. Zasada nadrzędna: cofanie nigdy nie nadpisuje i nie rusza pliku, o którym nie ma pewności, że jest tym samym.
///
/// - Tożsamość: przed cofnięciem pod ścieżką wynikową musi leżeć plik o zapisanej tożsamości (`resultIdentity`); inny plik pod tą
///   samą nazwą to odmowa.
/// - Miejsce przywrócenia musi być wolne (nie nadpisujemy); brakujące foldery są odtwarzane.
/// - Przywracany plik nie może zostać od razu przetworzony ponownie przez aktywną regułę (pętla „cofnij → reguła przenosi z powrotem”).
/// - Tagi i etykieta: cofamy tylko to, co zrobiła akcja; zmiany użytkownika po niej zostają, a etykieta zmieniona ręcznie to odmowa.
/// - Partia idzie od najnowszego wpisu; jeśli któryś krok odmówi, wcześniejsze znajdą plik nie tam, gdzie trzeba, i też odmówią.
public final class UndoCoordinator: @unchecked Sendable {
    private let operations: any FileOperating
    private let history: FileHistoryStore
    private let folders: @Sendable () -> [WatchedFolder]
    private let attributes: any FileAttributeReading
    private let now: @Sendable () -> Date
    private let evaluator = ConditionEvaluator()

    /// `folders` zwraca bieżące foldery z regułami (do kontroli ponownego przetworzenia).
    public init(
        operations: any FileOperating = LiveFileOperations(), history: FileHistoryStore,
        folders: @escaping @Sendable () -> [WatchedFolder] = { [] }, attributes: any FileAttributeReading = SystemFileAttributes(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.operations = operations
        self.history = history
        self.folders = folders
        self.attributes = attributes
        self.now = now
    }

    // MARK: - API

    public func undo(entryID: Int64) -> UndoResult {
        guard let entry = try? history.entry(id: entryID) else { return refuse(entryID, L("Nie ma takiego wpisu w historii.")) }
        return undo(entry)
    }

    /// Cofa partię od najnowszego wpisu. Wpisy, których nie da się cofnąć z natury (podgląd, błąd, kopia), są pomijane bez wyniku.
    public func undoBatch(_ batchID: UUID) -> [UndoResult] {
        guard let entries = try? history.batch(batchID) else { return [] }
        return entries.filter { $0.status == .applied && $0.undoable }.map(undo)
    }

    // MARK: - Jeden wpis

    private func undo(_ entry: HistoryEntry) -> UndoResult {
        guard let id = entry.id else { return refuse(nil, L("Wpis nie ma identyfikatora.")) }
        switch entry.status {
        case .undone: return refuse(id, L("Ten wpis został już cofnięty."))
        case .applied: break
        default: return refuse(id, L("Tylko wykonane akcje można cofnąć."))
        }
        guard entry.undoable else { return refuse(id, L("Tej akcji nie da się cofnąć (np. kopia albo otwarcie pliku).")) }
        switch entry.action {
        case "move", "rename", "sortIntoSubfolder": return undoMove(entry, id: id)
        case "trash": return undoMove(entry, id: id)
        case "unarchive": return undoUnarchive(entry, id: id)
        case "setColorLabel": return undoLabel(entry, id: id)
        case "addTags", "removeTags": return undoTags(entry, id: id)
        case "addComment": return undoComment(entry, id: id)
        case "setExtensionHidden", "setLocked": return undoFlag(entry, id: id)
        default: return refuse(id, L("Tej akcji nie da się cofnąć."))
        }
    }

    /// Przeniesienie, zmiana nazwy i Kosz: plik leży pod `destinationPath` i wraca na `sourcePath`.
    private func undoMove(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let current = entry.destinationPath, !current.isEmpty else { return refuse(id, L("Wpis nie zna obecnej ścieżki pliku.")) }
        let restore = entry.sourcePath
        if let problem = identityProblem(entry, at: current) { return refuse(id, problem) }
        if operations.exists(restore) { return refuse(id, L("Miejsce przywrócenia jest zajęte: \(restore). Nic nie nadpisano.")) }
        if let rule = reprocessingRule(restoringFrom: current, to: restore) {
            return refuse(id, L("Reguła „\(rule)” od razu przeniosłaby plik z powrotem. Wyłącz ją albo zmień regułę i cofnij ponownie."))
        }
        do {
            try operations.createDirectory((restore as NSString).deletingLastPathComponent)
            try operations.move(current, to: restore)
        } catch {
            return fail(id, error)
        }
        _ = try? history.forgetPath(current)
        return finish(id, L("przywrócono do \(restore)"))
    }

    /// Rozpakowanie: wypakowany folder idzie do Kosza (odzyskiwalnie).
    private func undoUnarchive(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let extracted = entry.destinationPath, !extracted.isEmpty else { return refuse(id, L("Wpis nie zna folderu po rozpakowaniu.")) }
        if let problem = identityProblem(entry, at: extracted) { return refuse(id, problem) }
        if Self.hasItemsChanged(in: extracted, after: entry.timestamp) {
            return refuse(id, L("W wypakowanym folderze są pliki zmienione po rozpakowaniu: cofnięcie zabrałoby je do Kosza. Przenieś je albo usuń folder ręcznie."))
        }
        do { _ = try operations.trash(extracted) } catch { return fail(id, error) }
        _ = try? history.forgetRemovedFile(extracted)
        return finish(id, L("wypakowany folder przeniesiono do Kosza"))
    }

    private func undoLabel(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let payload = payload(of: entry), let previous = payload.previousLabel, let applied = payload.appliedLabel else {
            return refuse(id, L("Wpis nie ma danych potrzebnych do cofnięcia etykiety."))
        }
        guard let path = locate(entry) else { return refuse(id, L("Nie znaleziono pliku (zniknął albo to inny plik).")) }
        guard operations.colorLabel(at: path) == applied else {
            return refuse(id, L("Etykieta została zmieniona po akcji; nie nadpisuję jej."))
        }
        do { try operations.setColorLabel(previous, at: path) } catch { return fail(id, error) }
        return finish(id, L("przywrócono etykietę \(previous)"))
    }

    private func undoComment(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let payload = payload(of: entry), let previous = payload.previousComment, let applied = payload.appliedComment else {
            return refuse(id, L("Wpis nie ma danych potrzebnych do cofnięcia komentarza."))
        }
        guard let path = locate(entry) else { return refuse(id, L("Nie znaleziono pliku (zniknął albo to inny plik).")) }
        guard (SystemFileAttributes.stringAttribute(SystemFileAttributes.commentKey, at: path) ?? "") == applied else {
            return refuse(id, L("Komentarz został zmieniony po akcji; nie nadpisuję go."))
        }
        do { try FileActionExecutor.writeComment(previous, at: path) } catch { return fail(id, error) }
        return finish(id, L("przywrócono komentarz"))
    }

    private func undoFlag(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let payload = payload(of: entry), let previous = payload.previousFlag, let applied = payload.appliedFlag else {
            return refuse(id, L("Wpis nie ma danych potrzebnych do cofnięcia."))
        }
        guard let path = locate(entry) else { return refuse(id, L("Nie znaleziono pliku (zniknął albo to inny plik).")) }
        let url = URL(fileURLWithPath: path)
        let key: URLResourceKey = entry.action == "setLocked" ? .isUserImmutableKey : .hasHiddenExtensionKey
        let current = (try? url.resourceValues(forKeys: [key]))
        let now = entry.action == "setLocked" ? current?.isUserImmutable : current?.hasHiddenExtension
        guard now == applied else { return refuse(id, L("Ustawienie zostało zmienione po akcji; nie nadpisuję go.")) }
        do { try (url as NSURL).setResourceValue(previous, forKey: key) } catch { return fail(id, error) }
        return finish(id, L("przywrócono poprzednie ustawienie"))
    }

    private func undoTags(_ entry: HistoryEntry, id: Int64) -> UndoResult {
        guard let payload = payload(of: entry), let previous = payload.previousTags, let applied = payload.appliedTags else {
            return refuse(id, L("Wpis nie ma danych potrzebnych do cofnięcia tagów."))
        }
        guard let path = locate(entry) else { return refuse(id, L("Nie znaleziono pliku (zniknął albo to inny plik).")) }
        let current = operations.tags(at: path)
        let updated: [String]
        if entry.action == "addTags" {
            let added = applied.filter { !Self.contains(previous, $0) }
            updated = current.filter { !Self.contains(added, $0) }
        } else {
            let removed = previous.filter { !Self.contains(applied, $0) }
            updated = current + removed.filter { !Self.contains(current, $0) }
        }
        if updated != current {
            do { try operations.setTags(updated, at: path) } catch { return fail(id, error) }
        }
        return finish(id, L("cofnięto tagi"))
    }

    // MARK: - Weryfikacja

    /// `nil`, gdy pod `path` leży plik o zapisanej tożsamości.
    private func identityProblem(_ entry: HistoryEntry, at path: String) -> String? {
        guard let expected = entry.resultIdentity else { return L("Wpis nie zapisał tożsamości pliku, więc nie da się sprawdzić, że to ten sam plik.") }
        guard let actual = operations.identity(of: path) else { return L("Pliku nie ma już pod ścieżką \(path).") }
        return actual == expected ? nil : L("Pod ścieżką \(path) leży teraz inny plik. Nic nie ruszono.")
    }

    /// Gdzie plik z wpisu leży dziś: pierwotna ścieżka albo ścieżka z pamięci (plik mógł zostać przeniesiony przez inną regułę).
    private func locate(_ entry: HistoryEntry) -> String? {
        guard let expected = entry.resultIdentity else { return nil }
        if operations.identity(of: entry.sourcePath) == expected { return entry.sourcePath }
        let known = (try? history.pathRecords(for: expected)) ?? []
        return known.map(\.path).first { operations.identity(of: $0) == expected }
    }

    private func payload(of entry: HistoryEntry) -> UndoPayload? {
        entry.undoPayload.flatMap { try? JSONDecoder().decode(UndoPayload.self, from: Data($0.utf8)) }
    }

    private static func contains(_ tags: [String], _ tag: String) -> Bool {
        tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    // MARK: - Ponowne przetworzenie

    /// Nazwa aktywnej reguły, która od razu zmieniłaby plik po przywróceniu na `restore`; `nil`, gdy żadna.
    private func reprocessingRule(restoringFrom current: String, to restore: String) -> String? {
        let covering = folders().filter { $0.enabled && !$0.previewOnly && Self.covers($0, path: restore) }
        guard !covering.isEmpty, let snapshot = try? attributes.read(path: current) else { return nil }
        let placed = snapshot.relocated(to: restore)
        let date = now()
        for folder in covering {
            for rule in folder.rules where rule.enabled && !rule.isBlocked {
                guard evaluator.matches(rule.conditions, for: placed, context: EvaluationContext(now: date)) else { continue }
                var reserved = Set<String>()
                let planner = FilePlanner(exists: { [operations] in operations.exists($0) && $0 != current })
                let plan = planner.plan(rule, for: placed, now: date, reserved: &reserved)
                if plan.contains(where: { $0.status == .willRun }) { return rule.name }
                if !rule.continueMatching { break }
            }
        }
        return nil
    }

    /// Czy folder obejmuje ścieżkę: plik bezpośrednio w nim albo w podfolderze w granicach głębokości.
    public static func covers(_ folder: WatchedFolder, path: String) -> Bool {
        let root = ((folder.path as NSString).expandingTildeInPath as NSString).standardizingPath
        let parent = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        if parent == root { return true }
        guard parent.hasPrefix(root + "/") else { return false }
        let levels = parent.dropFirst(root.count + 1).split(separator: "/").count
        return levels <= folder.recursionDepth
    }

    // MARK: - Wyniki

    /// Zapas na zaokrąglenie dat plików i czas samego rozpakowania.
    static let unpackSlack: TimeInterval = 60
    static let maxCheckedItems = 10_000

    /// Czy ktoś dopisał lub zmienił coś w folderze po rozpakowaniu (data zmiany lub dodania późniejsza niż wpis historii).
    static func hasItemsChanged(in folder: String, after date: Date) -> Bool {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey]
        guard let items = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: keys) else { return false }
        let limit = date.addingTimeInterval(unpackSlack)
        var checked = 0
        for case let url as URL in items {
            checked += 1
            if checked > maxCheckedItems { return true }                  // za dużo, by sprawdzić: ostrożnie odmawiamy
            let values = try? url.resourceValues(forKeys: Set(keys))
            if [values?.contentModificationDate, values?.addedToDirectoryDate].contains(where: { ($0 ?? .distantPast) > limit }) { return true }
        }
        return false
    }

    private func refuse(_ id: Int64?, _ message: String) -> UndoResult { UndoResult(entryID: id, status: .refused, message: message) }

    private func fail(_ id: Int64, _ error: any Error) -> UndoResult {
        UndoResult(entryID: id, status: .failed, message: FileActionExecutor.describe(error))
    }

    private func finish(_ id: Int64, _ message: String) -> UndoResult {
        _ = try? history.markUndone(id: id, message: message)
        return UndoResult(entryID: id, status: .undone, message: message)
    }
}

extension FileSnapshot {
    /// To samo zdjęcie, tylko pod inną ścieżką i nazwą (do symulacji reguł na miejscu przywrócenia).
    func relocated(to newPath: String) -> FileSnapshot {
        var copy = self
        let url = URL(fileURLWithPath: newPath)
        copy.path = newPath
        copy.fileName = url.lastPathComponent
        copy.fileExtension = url.pathExtension
        copy.name = copy.fileExtension.isEmpty ? copy.fileName : String(copy.fileName.dropLast(copy.fileExtension.count + 1))
        return copy
    }
}
