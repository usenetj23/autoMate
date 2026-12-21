import AutoMateCore
import AutoMateApp
import AutoMateFiles
import Foundation
import Observation

/// Co pokazuje prawa kolumna sekcji „Pliki”.
public enum FileRulesRoute: Hashable, Sendable {
    case none
    case folder(UUID)
    case rule(folder: UUID, rule: UUID)
    case history
}

/// Foldery i reguły plikowe: lista, kolejność, włączanie, kopiowanie, edytor reguły i zapis.
///
/// Każda zmiana strukturalna zapisuje się od razu przez usługę (walidacja, plik, przeładowanie silnika). **Zapisy są szeregowane**
/// (`AsyncMutex`) i każda zmiana jest stosowana do najnowszego zestawu w chwili wykonania, więc dwa szybkie kliknięcia nie nadpisują
/// się nawzajem. Przed zapisem model porównuje się z plikiem na dysku: zmiana z zewnątrz jest wczytywana i zapis odmawia
/// (inaczej stary zestaw z pamięci skasowałby ręczną edycję). Edytor reguły żyje tu, a nie w widoku, żeby nawigacja nie gubiła
/// niezapisanych zmian bez pytania.
@MainActor @Observable
public final class FileRulesModel {
    public private(set) var set: FileRuleSet
    public private(set) var loadError: String?
    public private(set) var saveError: String?
    public private(set) var route: FileRulesRoute = .none
    public private(set) var editor: FileRuleEditorModel?
    /// Cel nawigacji czekający na decyzję „odrzuć niezapisane zmiany reguły”.
    public private(set) var pendingRoute: FileRulesRoute?
    /// Folder czekający na potwierdzenie wyjścia z trybu podglądu.
    public private(set) var pendingExecutionFolder: UUID?
    private var statuses: [UUID: FolderStatus] = [:]
    @ObservationIgnored private let service: any FileRulesServing
    @ObservationIgnored private let mutex = AsyncMutex()

    public init(service: any FileRulesServing) {
        self.service = service
        let loaded = service.load()
        set = loaded.set
        loadError = loaded.error
    }

    public func folder(_ id: UUID) -> WatchedFolder? { set.folders.first { $0.id == id } }
    public var hasUnsavedChanges: Bool { editor?.hasChanges == true }

    // MARK: - Nawigacja i edytor

    /// Niezapisane zmiany reguły wstrzymują przejście do czasu decyzji użytkownika.
    public func select(_ new: FileRulesRoute) {
        guard new != route else { return }
        if hasUnsavedChanges { pendingRoute = new } else { go(to: new) }
    }

    public func discardAndContinue() {
        guard let target = pendingRoute else { return }
        pendingRoute = nil
        go(to: target)
    }

    public func keepEditing() { pendingRoute = nil }

    /// Zamknięcie okna porzuca formularz (użytkownik już potwierdził) i wraca do stanu z dysku: otwarty edytor blokował
    /// `refreshFromDisk`, więc zmiany z zewnątrz (Skróty, synchronizacja) nie docierały do menu paska.
    public func close() {
        pendingRoute = nil
        go(to: .none)
        Task { await refreshFromDisk() }
    }

    private func go(to new: FileRulesRoute) {
        route = new
        if case .rule(let folderID, let ruleID) = new, let folder = folder(folderID) {
            let rule = folder.rules.first { $0.id == ruleID }
            let others = Set(folder.rules.filter { $0.id != ruleID }.map(\.name))
            editor = FileRuleEditorModel(rule: rule, existingNames: others, folderPath: folder.path, recursionDepth: folder.recursionDepth)
        } else {
            editor = nil
        }
    }

    /// Zapisuje szkic reguły z edytora; po sukcesie edytor uznaje stan za zapisany (bez fałszywych „niezapisanych zmian”).
    @discardableResult
    public func saveEditor() async -> Bool {
        guard let editor, editor.canSave, case .rule(let folderID, _) = route else { return false }
        let rule = editor.result()
        guard await saveRule(rule, in: folderID) else { return false }
        editor.markSaved()
        route = .rule(folder: folderID, rule: rule.id)
        return true
    }

    // MARK: - Foldery

    public func addFolder(path: String) async {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = WatchedFolder(path: trimmed)
        let added = await apply { set in
            if let problem = folder.problems.first(where: { !$0.hasPrefix(FileRule.blockedPrefix) }) { return problem }
            let key = Self.normalized(trimmed)
            if set.folders.contains(where: { Self.normalized($0.path) == key }) { return L("Ten folder jest już na liście.") }
            set.folders.append(folder)
            return nil
        }
        if added { select(.folder(folder.id)) }
    }

    public func removeFolder(_ id: UUID) async {
        guard await apply({ set in set.folders.removeAll { $0.id == id }; return nil }) else { return }
        if case .folder(let selected) = route, selected == id { go(to: .none) }
        if case .rule(let selected, _) = route, selected == id { go(to: .none) }
    }

    public func setFolderEnabled(_ id: UUID, _ enabled: Bool) async { await updateFolder(id) { $0.enabled = enabled } }

    public func setRecursionDepth(_ id: UUID, _ depth: Int) async {
        let clamped = min(max(depth, WatchedFolder.recursionLimits.lowerBound), WatchedFolder.recursionLimits.upperBound)
        await updateFolder(id) { $0.recursionDepth = clamped }
    }

    /// Powrót do podglądu jest od razu; **wyjście z podglądu wymaga potwierdzenia** (`confirmExecution`), bo odtąd reguły zmieniają pliki.
    public func requestPreviewOnly(_ id: UUID, _ previewOnly: Bool) async {
        if previewOnly {
            await updateFolder(id) { $0.previewOnly = true }
        } else {
            pendingExecutionFolder = id
        }
    }

    /// `id` przekazuje widok z chwili kliknięcia: zamknięcie alertu woła `cancelExecution` zanim wystartuje `Task` przycisku,
    /// więc `pendingExecutionFolder` bywa już puste (wcześniej przez to „Wyłącz podgląd” nie robiło nic).
    public func confirmExecution(_ id: UUID) async {
        pendingExecutionFolder = nil
        await updateFolder(id) { $0.previewOnly = false }
    }

    public func cancelExecution() { pendingExecutionFolder = nil }

    // MARK: - Reguły

    /// Reguła o tym samym identyfikatorze zastępuje starą (edycja), inaczej trafia na koniec folderu (nowa). `true`, gdy zapisano.
    @discardableResult
    public func saveRule(_ rule: FileRule, in folderID: UUID) async -> Bool {
        await updateFolder(folderID) { folder in
            if let index = folder.rules.firstIndex(where: { $0.id == rule.id }) { folder.rules[index] = rule } else { folder.rules.append(rule) }
        }
    }

    public func deleteRule(_ id: UUID, in folderID: UUID) async {
        guard await updateFolder(folderID, { $0.rules.removeAll { $0.id == id } }) else { return }
        if case .rule(_, let selected) = route, selected == id { go(to: .folder(folderID)) }
    }

    /// Kopia obok oryginału, **wyłączona** (zanim się jej przyjrzysz, nie ma prawa nic zrobić).
    public func duplicateRule(_ id: UUID, in folderID: UUID) async {
        await updateFolder(folderID) { folder in
            guard let index = folder.rules.firstIndex(where: { $0.id == id }) else { return }
            var copy = folder.rules[index]
            copy.id = UUID()
            copy.name = Self.uniqueName(copy.name + L(" (kopia)"), among: folder.rules)
            copy.enabled = false
            folder.rules.insert(copy, at: index + 1)
        }
    }

    /// Kopia do innego folderu: **wyłączona** i z unikalną tam nazwą (ścieżki z reguły mogą nie pasować do nowego miejsca).
    public func copyRule(_ id: UUID, from source: UUID, to target: UUID) async {
        guard var copy = folder(source)?.rules.first(where: { $0.id == id }) else { return }
        copy.id = UUID()
        copy.enabled = false
        await updateFolder(target) { folder in
            folder.rules.append(copy)                                        // nazwy nie są kluczami: kopia do innego folderu zachowuje nazwę
        }
    }

    /// Import (np. z Hazela): reguły o tej samej treści co już obecne w folderze są pomijane (nazwy mogą się powtarzać, jak w Hazelu), a wszystkie
    /// importowane reguły są **wyłączone**: pochodzą z cudzego pliku i mogą zawierać skrypty, więc najpierw trzeba je obejrzeć (podgląd,
    /// edytor), a dopiero potem włączyć. Zwraca liczbę dopisanych reguł.
    @discardableResult
    public func importRules(_ rules: [FileRule], into folderID: UUID) async -> Int {
        var added = 0
        await updateFolder(folderID) { folder in
            for var rule in rules where !folder.rules.contains(where: { $0.sameDefinition(as: rule) }) {
                rule.enabled = rule.enabled && folder.previewOnly            // stan z importu tylko w podglądzie; folder wykonujący akcje dostaje wyłączone
                folder.rules.append(rule)
                added += 1
            }
        }
        return added
    }

    /// Import całej biblioteki: dla każdego folderu (istniejącego albo nowego, w trybie podglądu) dopisuje reguły, **wyłączone**, pomijając
    /// nazwy już obecne. Jedna transakcja na plik reguł. Wynik: liczba folderów, nowych folderów i dopisanych reguł.
    public func importHazelLibrary(_ items: [(path: String, rules: [FileRule])]) async -> (folders: Int, newFolders: Int, rules: Int) {
        var folders = 0, created = 0, added = 0
        _ = await apply { set in
            folders = 0; created = 0; added = 0                                   // `apply` może wywołać zmianę ponownie na świeżym zestawie
            for item in items where !item.path.isEmpty {
                let key = Self.normalized(item.path)
                let index: Int
                if let found = set.folders.firstIndex(where: { Self.normalized($0.path) == key }) {
                    index = found
                } else {
                    let folder = WatchedFolder(path: item.path)
                    if folder.problems.contains(where: { !$0.hasPrefix(FileRule.blockedPrefix) }) { continue }
                    set.folders.append(folder)
                    index = set.folders.count - 1
                    created += 1
                }
                folders += 1
                let preview = set.folders[index].previewOnly
                for var rule in item.rules where !set.folders[index].rules.contains(where: { $0.sameDefinition(as: rule) }) {
                    rule.enabled = rule.enabled && preview
                    set.folders[index].rules.append(rule)
                    added += 1
                }
            }
            return nil
        }
        return (folders, created, added)
    }

    public func moveRule(from: Int, to: Int, in folderID: UUID) async {
        await updateFolder(folderID) { folder in
            guard folder.rules.indices.contains(from) else { return }
            let rule = folder.rules.remove(at: from)
            folder.rules.insert(rule, at: min(max(to, 0), folder.rules.count))
        }
    }

    /// Przesuwa regułę o `delta` miejsc (−1 w górę, +1 w dół); reguły wykonują się od góry, więc to zmienia pierwszeństwo.
    public func moveRule(_ id: UUID, by delta: Int, in folderID: UUID) async {
        guard let folder = folder(folderID), let index = folder.rules.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard folder.rules.indices.contains(target) else { return }
        await moveRule(from: index, to: target, in: folderID)
    }

    /// Przeciąganie myszą: reguła `id` ląduje na miejscu reguły `target` (pozostałe się przesuwają). Nieznane identyfikatory nic nie robią.
    public func moveRule(_ id: UUID, onto target: UUID, in folderID: UUID) async {
        guard id != target, let folder = folder(folderID), let from = folder.rules.firstIndex(where: { $0.id == id }),
              let to = folder.rules.firstIndex(where: { $0.id == target }) else { return }
        await moveRule(from: from, to: to, in: folderID)
    }

    /// Grupa folderu (pusty tekst = bez grupy). Nowa nazwa staje się zadeklarowaną grupą.
    public func setFolderGroup(_ id: UUID, _ group: String) async {
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = await apply { set in
            guard let index = set.folders.firstIndex(where: { $0.id == id }) else { return L("Nie ma takiego folderu.") }
            // istniejąca grupa o tej samej nazwie (bez względu na wielkość liter) wygrywa z nową pisownią
            let canonical = set.allGroups.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
            set.folders[index].group = trimmed.isEmpty ? nil : canonical
            if !trimmed.isEmpty, !set.groups.contains(canonical) { set.groups.append(canonical) }
            return nil
        }
    }

    /// Nazwa folderu do pokazania na listach: ostatni człon ścieżki; przy dwóch folderach o tej samej nazwie dopisuje nadrzędny w nawiasie
    /// (pełna ścieżka jest w szczegółach folderu i w podpowiedziach).
    public func displayName(of folder: WatchedFolder) -> String {
        func url(_ f: WatchedFolder) -> URL { URL(fileURLWithPath: (f.path as NSString).expandingTildeInPath) }
        let last = url(folder).lastPathComponent.isEmpty ? folder.path : url(folder).lastPathComponent
        let clash = self.set.folders.filter { url($0).lastPathComponent == last }.count > 1
        return clash ? "\(last) (\(url(folder).deletingLastPathComponent().lastPathComponent))" : last
    }

    /// Nazwy grup w kolejności wyświetlania (także puste).
    public var groupNames: [String] { self.set.allGroups }

    /// Nowa, początkowo pusta grupa (jak „New Group” w Hazelu). Zwraca `false`, gdy nazwa jest pusta albo już jest.
    @discardableResult
    public func addGroup(_ name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await apply { set in
            if set.allGroups.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { return L("Grupa „\(trimmed)” już istnieje.") }
            set.groups.append(trimmed)
            return nil
        }
    }

    public func renameGroup(_ old: String, to new: String) async {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old else { return }
        _ = await apply { set in
            if trimmed.caseInsensitiveCompare(old) != .orderedSame, set.allGroups.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return L("Grupa „\(trimmed)” już istnieje.")
            }
            var groups = set.allGroups
            if let index = groups.firstIndex(of: old) { groups[index] = trimmed }
            set.groups = groups
            for i in set.folders.indices where set.folders[i].group == old { set.folders[i].group = trimmed }
            return nil
        }
    }

    /// Usuwa grupę; jej foldery zostają, tylko bez grupy.
    public func deleteGroup(_ name: String) async {
        _ = await apply { set in
            set.groups.removeAll { $0 == name }
            for i in set.folders.indices where set.folders[i].group == name { set.folders[i].group = nil }
            return nil
        }
    }

    /// Przesuwa grupę w kolejności wyświetlania.
    public func moveGroup(_ name: String, by delta: Int) async {
        _ = await apply { set in
            var groups = set.allGroups
            guard let index = groups.firstIndex(of: name), groups.indices.contains(index + delta) else { return nil }
            groups.swapAt(index, index + delta)
            set.groups = groups
            return nil
        }
    }

    public func setRuleEnabled(_ id: UUID, _ enabled: Bool, in folderID: UUID) async {
        if enabled, let rule = folder(folderID)?.rules.first(where: { $0.id == id }), rule.isBlocked {
            return fail(L("Reguła „\(rule.name)” jest zablokowana: \(rule.blockedReasons.joined(separator: "; "))."))
        }
        await updateFolder(folderID) { folder in
            guard let index = folder.rules.firstIndex(where: { $0.id == id }) else { return }
            folder.rules[index].enabled = enabled
        }
    }

    // MARK: - Stan i opisy

    public func refreshStatuses() async { statuses = await service.status().folders }

    /// Powód niedostępności folderu (odmontowany dysk, brak folderu, brak dostępu); `nil`, gdy jest w porządku.
    public func statusText(for folderID: UUID) -> String? {
        if case .unavailable(let reason)? = statuses[folderID] { return reason }
        return nil
    }

    public func summary(of folder: WatchedFolder) -> String {
        let rules = folder.rules
        return L("\(rules.count) reguł: aktywnych \(rules.filter(\.enabled).count), wyłączonych \(rules.filter { !$0.enabled }.count), ")
            + L("wymaga uwagi \(rules.filter(\.isBlocked).count)")
    }

    // MARK: - Zapis

    @discardableResult
    private func updateFolder(_ id: UUID, _ change: @escaping (inout WatchedFolder) -> Void) async -> Bool {
        await apply { set in
            guard let index = set.folders.firstIndex(where: { $0.id == id }) else { return L("Tego folderu już nie ma na liście.") }
            change(&set.folders[index])
            return nil
        }
    }

    /// Wczytuje plik reguł, który zmienił się poza programem (np. przejęty z synchronizacji). Silnik przeładowuje się sam, ale lista
    /// w oknie była czytana tylko przy tworzeniu modelu, więc po przejęciu pokazywała stary (np. pusty) zestaw. Otwarty edytor reguły
    /// ma pierwszeństwo (nie gubimy niezapisanych zmian), a błędny plik nie zastępuje ostatniego dobrego zestawu.
    public func refreshFromDisk() async {
        await mutex.run {
            let disk = service.load()
            if let error = disk.error { loadError = error; return }
            loadError = nil
            guard editor == nil, disk.set != set else { return }
            set = disk.set
        }
    }

    /// Jedyna droga zmiany zestawu. Pod blokadą: sprawdza plik na dysku, stosuje zmianę do **najnowszego** zestawu i zapisuje.
    /// `change` zwraca tekst błędu, żeby przerwać bez zapisu. `true`, gdy zapisano.
    private func apply(_ change: (inout FileRuleSet) -> String?) async -> Bool {
        await mutex.run {
            let disk = service.load()
            if let error = disk.error {
                loadError = error
                fail(L("Plik reguł ma błąd i zapis jest wstrzymany (nadpisałby jego treść): \(error)"))
                return false
            }
            loadError = nil
            if disk.set != set {
                set = disk.set
                fail(L("Plik reguł zmienił się na dysku (poza programem): wczytano go ponownie. Powtórz zmianę."))
                return false
            }
            var new = set
            if let problem = change(&new) { fail(problem); return false }
            if new == set { saveError = nil; return true }                                  // zmiana bez skutku: bez zbędnego zapisu pliku
            if let problem = new.savingProblems.first { fail(problem); return false }
            do {
                try await service.save(new)
            } catch {
                fail(L("Nie udało się zapisać reguł: \(String(describing: error))"))
                return false
            }
            set = new
            saveError = nil
            return true
        }
    }

    private func fail(_ message: String) { saveError = message }

    private static func normalized(_ path: String) -> String {
        ((path as NSString).expandingTildeInPath as NSString).standardizingPath.lowercased()
    }

    private static func uniqueName(_ wanted: String, among rules: [FileRule]) -> String {
        let taken = Set(rules.map { $0.name.lowercased() })
        guard taken.contains(wanted.lowercased()) else { return wanted }
        var number = 2
        while taken.contains("\(wanted) \(number)".lowercased()) { number += 1 }
        return "\(wanted) \(number)"
    }
}
