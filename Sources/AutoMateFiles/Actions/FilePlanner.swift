import AutoMateCore
import Foundation

public enum PlanStatus: Equatable, Sendable {
    /// Akcja zostanie wykonana.
    case willRun
    /// Nic do zrobienia (plik już jest w celu, tagi już są, etykieta ta sama): nie kończy reguły i nie trafia do historii.
    case noChange(String)
    /// Pominięta z powodu kolizji nazwy przy polityce `skip`; kończy reguły dla tego pliku.
    case skipped(String)
    /// Nie da się jej wykonać (zablokowany plik, brak daty, to nie archiwum…); kończy reguły dla tego pliku.
    case blocked(String)
    /// Wcześniejsza akcja tej reguły została pominięta albo zablokowana, więc ta nie jest rozważana.
    case notReached
}

/// Jedna akcja reguły zaplanowana dla jednego pliku. Planowanie niczego nie zmienia w systemie plików.
public struct PlannedAction: Equatable, Sendable {
    public var action: FileAction
    public var status: PlanStatus
    /// Ścieżka pliku przed akcją (po poprzednich akcjach reguły).
    public var source: String
    /// Ścieżka wynikowa (przeniesienie, kopia, zmiana nazwy, rozpakowanie); `nil` dla akcji bez nowej ścieżki.
    public var destination: String?
    /// Utworzy brakujące foldery na ścieżce docelowej.
    public var createsFolders: Bool
    /// Tagi albo etykieta po akcji (do podglądu i do cofnięcia).
    public var note: String?
    /// Istniejący plik w celu, który zostanie zastąpiony (idzie do Kosza przed przeniesieniem; polityka `replace`).
    public var replaces: String?
    /// Zamiast umieszczać plik, wyrzuć go do Kosza (polityka `throwAway` albo duplikat); plik znika z dalszych akcji.
    public var discardsSource: Bool

    public init(
        action: FileAction, status: PlanStatus, source: String, destination: String? = nil, createsFolders: Bool = false,
        note: String? = nil, replaces: String? = nil, discardsSource: Bool = false
    ) {
        self.replaces = replaces
        self.discardsSource = discardsSource
        self.action = action
        self.status = status
        self.source = source
        self.destination = destination
        self.createsFolders = createsFolders
        self.note = note
    }
}

/// Jedno miejsce, które liczy cel i status każdej akcji. Podgląd, „Uruchom teraz” i obserwator używają tej samej funkcji, więc nie
/// mogą dać różnych wyników (zasada z badania Forela).
///
/// Reguły: nigdy nie nadpisujemy (kolizja nazwy = numer jak w Finderze albo pominięcie); zablokowany plik (`uchg`) nie jest
/// przenoszony, przemianowywany, kasowany ani oznaczany; przeniesienie do folderu, w którym plik już jest, to „bez zmian”;
/// folder nie trafia do samego siebie.
public struct FilePlanner: Sendable {
    public let exists: @Sendable (String) -> Bool
    public let renderer: PatternRenderer
    /// Czy w folderze jest plik o identycznej treści co `source` (ścieżka tego pliku albo `nil`); wołane tylko przy opcji „odrzuć duplikat”.
    public let duplicateOf: @Sendable (_ source: String, _ folder: String) -> String?
    /// Czy dwie ścieżki wskazują ten sam element na dysku (urządzenie + i-węzeł), niezależnie od pisowni: wielkość liter na APFS bez
    /// rozróżniania, dowiązania, `..`. Planer porównuje nim cel z przenoszonym plikiem i jego folderami nadrzędnymi.
    public let sameItem: @Sendable (_ a: String, _ b: String) -> Bool
    /// Katalog domowy z Koszem (`~/.Trash`) dla „usuń z Kosza”; testy podają piaskownicę.
    public let trashHome: String

    /// `exists` odpowiada, czy ścieżka jest zajęta (także przez zerwany symlink).
    public init(
        exists: @escaping @Sendable (String) -> Bool, renderer: PatternRenderer = PatternRenderer(),
        duplicateOf: @escaping @Sendable (String, String) -> String? = { FileDuplicateFinder.find($0, inFolder: $1) },
        sameItem: @escaping @Sendable (String, String) -> Bool = FilePlanner.sameItemOnDisk, trashHome: String = NSHomeDirectory()
    ) {
        self.trashHome = trashHome
        self.exists = exists
        self.renderer = renderer
        self.duplicateOf = duplicateOf
        self.sameItem = sameItem
    }

    public static func sameItemOnDisk(_ a: String, _ b: String) -> Bool {
        guard let first = FileIdentity.of(path: a) else { return false }
        return FileIdentity.of(path: b) == first
    }

    private func isSame(_ a: String, _ b: String) -> Bool { a == b || sameItem(a, b) }

    /// `folder` to `path` albo jeden z jego folderów nadrzędnych (sprawdzane po tożsamości, nie po tekście).
    private func contains(_ folder: String, _ path: String) -> Bool {
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, parent != "/" {
            if isSame(parent, folder) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }

    /// `reserved` to ścieżki zajęte przez wcześniejsze plany w tym samym przebiegu (kolizje między plikami podglądu).
    /// Plik już w swoim podfolderze (przy obserwowaniu podfolderów): bez tego zagnieżdżałby się w nieskończoność. Ze znanym
    /// folderem obserwowanym porównanie jest dokładne (cel liczony od niego); sama końcówka ścieżki myliła obcy folder o tej
    /// samej nazwie z podfolderem sortowania.
    private func isAlreadySorted(_ state: State, pattern: FilePattern, now: Date, renderedTarget: String) -> Bool {
        let relative = String(renderedTarget.dropFirst(state.folder.count + 1))
        guard let root = state.root, state.folder.hasPrefix(root + "/") else { return state.folder.hasSuffix("/" + relative) }
        // Folder, z którego sortowano, leży tyle poziomów wyżej, ile członów ma wzorzec (`{year}/{month}` = 2); sprawdzamy, czy
        // posortowanie z niego dałoby właśnie bieżący folder. Działa także głębiej niż w samym folderze obserwowanym.
        let levels = pattern.raw.split(separator: "/").count
        var origin = state.folder
        for _ in 0..<levels { origin = (origin as NSString).deletingLastPathComponent }
        guard origin == root || origin.hasPrefix(root + "/"),
              let fromOrigin = try? renderer.renderDestination(FilePattern(origin + "/" + pattern.raw), for: state.snapshot, now: now)
        else { return false }
        return state.folder == fromOrigin
    }

    public func plan(_ rule: FileRule, for snapshot: FileSnapshot, now: Date, reserved: inout Set<String>, watchedRoot: String? = nil) -> [PlannedAction] {
        var state = State(path: snapshot.path, snapshot: snapshot)
        state.root = watchedRoot
        var out: [PlannedAction] = []
        var stopped = false
        for action in rule.actions {
            if stopped {
                out.append(PlannedAction(action: action, status: .notReached, source: state.path))
                continue
            }
            let planned = plan(action, &state, now: now, reserved: &reserved)
            out.append(planned)
            switch planned.status {
            case .skipped, .blocked: stopped = true
            default: if planned.discardsSource { stopped = true }               // plik poszedł do Kosza: dalsze akcje go nie obejmują
            }
        }
        return out
    }

    private struct State {
        var path: String
        var snapshot: FileSnapshot
        var tags: [String]
        var label: Int
        /// Obserwowany folder (do „zachowaj ścieżkę względną”); `nil` = nieznany.
        var root: String?
        init(path: String, snapshot: FileSnapshot) {
            self.path = path
            self.snapshot = snapshot
            tags = snapshot.tags
            label = snapshot.colorLabel
        }
        var fileName: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }

    private func plan(_ action: FileAction, _ state: inout State, now: Date, reserved: inout Set<String>) -> PlannedAction {
        let source = state.path
        func blocked(_ message: String) -> PlannedAction { PlannedAction(action: action, status: .blocked(message), source: source) }
        let mutates: Bool
        switch action {
        case .copy, .open, .runShortcut, .runScript, .importToPhotos: mutates = false
        case .system(let system): mutates = system.mutatesFile
        default: mutates = true
        }
        if mutates, state.snapshot.isLocked { return blocked(L("Plik jest zablokowany.")) }

        switch action {
        case .move(let pattern, let conflict, let options):
            let folder: String
            do { folder = try renderer.renderDestination(pattern, for: state.snapshot, now: now) } catch { return blocked("\(error)") }
            if state.snapshot.isDirectory, folder == source || folder.hasPrefix(source + "/") { return blocked(L("Folder nie może trafić do samego siebie.")) }
            if folder == state.folder, !options.keepParentFolder { return PlannedAction(action: action, status: .noChange(L("Plik już jest w folderze docelowym.")), source: source) }
            return place(action, &state, folder: folder, conflict: conflict, options: options, moving: true, reserved: &reserved)

        case .copy(let pattern, let conflict, let options):
            let folder: String
            do { folder = try renderer.renderDestination(pattern, for: state.snapshot, now: now) } catch { return blocked("\(error)") }
            if state.snapshot.isDirectory, folder == source || folder.hasPrefix(source + "/") { return blocked(L("Folder nie może zostać skopiowany do samego siebie.")) }
            if folder == state.folder, !options.keepParentFolder { return blocked(L("Kopia w tym samym folderze nadpisałaby nazwę: użyj zmiany nazwy.")) }
            return place(action, &state, folder: folder, conflict: conflict, options: options, moving: false, reserved: &reserved)

        case .rename(let pattern, let conflict):
            return rename(action, &state, pattern: pattern, conflict: conflict, now: now, reserved: &reserved)

        case .trash:
            return PlannedAction(action: action, status: .willRun, source: source)

        case .deleteFromTrash:
            guard TrashLocation.contains(source, home: trashHome) else { return blocked(L("Trwale można usuwać tylko elementy, które już leżą w Koszu.")) }
            return PlannedAction(action: action, status: .willRun, source: source, note: L("nieodwracalne"))

        case .setColorLabel(let label):
            if state.label == label.number { return PlannedAction(action: action, status: .noChange(L("Etykieta jest już ustawiona.")), source: source) }
            state.label = label.number
            return PlannedAction(action: action, status: .willRun, source: source, note: "etykieta \(label.number)")

        case .addTags(let tags):
            let added = tags.filter { tag in !state.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            if added.isEmpty { return PlannedAction(action: action, status: .noChange(L("Wszystkie tagi już są.")), source: source) }
            state.tags += added
            return PlannedAction(action: action, status: .willRun, source: source, note: state.tags.joined(separator: ", "))

        case .removeTags(let tags):
            let remaining = state.tags.filter { tag in !tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            if remaining.count == state.tags.count { return PlannedAction(action: action, status: .noChange(L("Żadnego z tych tagów nie ma.")), source: source) }
            state.tags = remaining
            return PlannedAction(action: action, status: .willRun, source: source, note: remaining.joined(separator: ", "))

        case .unarchive(let pattern):
            guard Self.isArchive(state.snapshot) else { return blocked(L("To nie jest archiwum.")) }
            let parent: String
            do { parent = try pattern.map { try renderer.renderDestination($0, for: state.snapshot, now: now) } ?? state.folder } catch { return blocked("\(error)") }
            let folderName = Self.archiveFolderName(state.fileName)
            let target = free(parent + "/" + folderName, reserved: &reserved)
            return PlannedAction(action: action, status: .willRun, source: source, destination: target, createsFolders: !exists(parent))

        case .open:
            return PlannedAction(action: action, status: .willRun, source: source)

        case .sortIntoSubfolder(let pattern):
            if state.folder.contains("{") || state.folder.contains("}") { return blocked(L("Folder pliku zawiera nawiasy klamrowe, których wzorzec nie umie obsłużyć.")) }
            let target: String
            do { target = try renderer.renderDestination(FilePattern(state.folder + "/" + pattern.raw), for: state.snapshot, now: now) } catch { return blocked("\(error)") }
            if state.folder == target || isAlreadySorted(state, pattern: pattern, now: now, renderedTarget: target) {
                return PlannedAction(action: action, status: .noChange(L("Plik już leży w tym podfolderze.")), source: source)
            }
            return place(action, &state, folder: target, conflict: .number, options: PlacementOptions(), moving: true, reserved: &reserved)

        case .importToPhotos(let album):
            return PlannedAction(action: action, status: .willRun, source: source, note: album.map { L("import do Zdjęć (album „\($0)”)") } ?? L("import do Zdjęć"))

        case .system(let system):
            return planSystem(system, action, &state, now: now, reserved: &reserved)

        case .runShortcut(let name):
            return PlannedAction(action: action, status: .willRun, source: source, note: L("Skrót „\(name)”"))

        case .runScript(let script):
            let kind = script.language == .shell ? L("skrypt powłoki") : script.language == .appleScript ? "AppleScript" : "JavaScript (JXA)"
            return PlannedAction(action: action, status: .willRun, source: source, note: kind)
        }
    }

    // MARK: - Akcje systemowe

    private func planSystem(_ system: SystemAction, _ action: FileAction, _ state: inout State, now: Date, reserved: inout Set<String>) -> PlannedAction {
        let source = state.path
        switch system {
        case .archive:
            if state.snapshot.isDirectory == false, FilePlanner.isArchive(state.snapshot) { return PlannedAction(action: action, status: .noChange(L("To już jest archiwum.")), source: source) }
            let target = free(state.folder + "/" + (state.fileName as NSString).deletingPathExtension.nonEmpty(or: state.fileName) + ".zip", reserved: &reserved)
            return PlannedAction(action: action, status: .willRun, source: source, destination: target)
        case .makeAlias(let pattern):
            let folder: String
            do { folder = try pattern.map { try renderer.renderDestination($0, for: state.snapshot, now: now) } ?? state.folder } catch { return PlannedAction(action: action, status: .blocked("\(error)"), source: source) }
            let target = free(folder + "/" + state.fileName + " alias", reserved: &reserved)
            return PlannedAction(action: action, status: .willRun, source: source, destination: target, createsFolders: !exists(folder))
        case .setLocked(let locked):
            if locked == state.snapshot.isLocked { return PlannedAction(action: action, status: .noChange(locked ? L("Plik już jest zablokowany.") : L("Plik nie jest zablokowany.")), source: source) }
            state.snapshot.isLocked = locked                                  // kolejne akcje tej reguły widzą już nowy stan
            return PlannedAction(action: action, status: .willRun, source: source, note: locked ? L("zablokuj") : L("odblokuj"))
        case .ignore:
            return PlannedAction(action: action, status: .willRun, source: source, note: L("plik pominięty przez kolejne reguły"))
        case .syncTo(let pattern):
            let folder: String
            do { folder = try renderer.renderDestination(pattern, for: state.snapshot, now: now) } catch { return PlannedAction(action: action, status: .blocked("\(error)"), source: source) }
            if folder == state.folder { return PlannedAction(action: action, status: .blocked(L("Synchronizacja do tego samego folderu nic nie da.")), source: source) }
            if state.snapshot.isDirectory, folder == source || folder.hasPrefix(source + "/") { return PlannedAction(action: action, status: .blocked(L("Folder nie może synchronizować się do samego siebie.")), source: source) }
            return PlannedAction(action: action, status: .willRun, source: source, destination: folder + "/" + state.fileName, createsFolders: !exists(folder), note: L("synchronizuj (bez kasowania w celu)"))
        case .upload(let url):
            return PlannedAction(action: action, status: .willRun, source: source, note: L("wyślij na \(url)"))
        case .runRulesOnContents:
            guard state.snapshot.isDirectory else { return PlannedAction(action: action, status: .noChange(L("To nie jest folder.")), source: source) }
            return PlannedAction(action: action, status: .willRun, source: source, note: L("reguły na zawartości folderu"))
        case .pause(let seconds):
            return PlannedAction(action: action, status: .willRun, source: source, note: "czekaj \(seconds) s")
        case .runAutomator(let path):
            return PlannedAction(action: action, status: .willRun, source: source, note: "Automator: \((path as NSString).lastPathComponent)")
        default:
            return PlannedAction(action: action, status: .willRun, source: source)
        }
    }

    // MARK: - Przeniesienie i kopia

    private func place(
        _ action: FileAction, _ state: inout State, folder rawFolder: String, conflict: ConflictPolicy, options: PlacementOptions,
        moving: Bool, reserved: inout Set<String>
    ) -> PlannedAction {
        let source = state.path
        // „Zachowaj folder nadrzędny”: cel to <cel>/<folder, w którym leży plik>/<plik>.
        var folder = options.keepParentFolder ? rawFolder + "/" + (state.folder as NSString).lastPathComponent : rawFolder
        if options.keepRelativePath, let root = state.root, state.folder.hasPrefix(root + "/") {
            folder = rawFolder + "/" + state.folder.dropFirst(root.count + 1)            // ścieżka względem obserwowanego folderu
        }
        let wanted = folder + "/" + state.fileName
        // Cel po uwzględnieniu „zachowaj folder nadrzędny / ścieżkę względną” albo zapisany inną pisownią to ten sam folder, w którym
        // plik już leży: przeniesienie nic nie zmienia, a kopia w tym samym miejscu jest zablokowana (inaczej kolizja „z samym sobą”
        // wyrzucała plik do Kosza albo nadawała mu numer).
        if isSame(folder, state.folder) || isSame(wanted, source) {
            return moving
                ? PlannedAction(action: action, status: .noChange(L("Plik już jest w folderze docelowym.")), source: source)
                : PlannedAction(action: action, status: .blocked(L("Kopia w tym samym folderze nadpisałaby nazwę: użyj zmiany nazwy.")), source: source)
        }
        let creates = !exists(folder)
        // Przy kopii „odrzucenie” znaczy „nie kopiuj”: oryginał ma zostać na miejscu, więc nigdy nie idzie do Kosza.
        if options.throwAwayDuplicate, let duplicate = duplicateOf(source, folder) {
            guard moving else {
                return PlannedAction(action: action, status: .skipped(L("W folderze docelowym jest już taki sam plik „\((duplicate as NSString).lastPathComponent)”.")), source: source)
            }
            return PlannedAction(action: action, status: .willRun, source: source, note: L("duplikat „\((duplicate as NSString).lastPathComponent)”: nowy plik idzie do Kosza"), discardsSource: true)
        }
        let target: String
        var replaces: String?
        if exists(wanted) || reserved.contains(wanted) {
            switch conflict {
            case .skip:
                return PlannedAction(action: action, status: .skipped(L("W folderze docelowym jest już „\(state.fileName)”.")), source: source)
            case .throwAway where !moving:
                return PlannedAction(action: action, status: .skipped(L("W folderze docelowym jest już „\(state.fileName)”.")), source: source)
            case .throwAway:
                return PlannedAction(action: action, status: .willRun, source: source, note: L("w celu jest już „\(state.fileName)”: nowy plik idzie do Kosza"), discardsSource: true)
            case .replace where contains(wanted, source):
                // Zastąpienie folderu, w którym leży przenoszony plik, wyrzuciłoby do Kosza ten plik razem z sąsiadami.
                return PlannedAction(action: action, status: .blocked(L("Cel „\(state.fileName)” zawiera przenoszony plik: nie można go zastąpić.")), source: source)
            case .replace where exists(wanted) && !reserved.contains(wanted) && wanted != source:
                target = wanted
                replaces = wanted
                reserved.insert(target)
            default:
                target = free(wanted, reserved: &reserved)
            }
        } else {
            target = wanted
            reserved.insert(target)
        }
        if moving { state.path = target }
        return PlannedAction(action: action, status: .willRun, source: source, destination: target, createsFolders: creates,
                             note: replaces == nil ? nil : L("zastępuje istniejący plik (stary do Kosza)"), replaces: replaces)
    }

    private func rename(
        _ action: FileAction, _ state: inout State, pattern: FilePattern, conflict: ConflictPolicy, now: Date, reserved: inout Set<String>
    ) -> PlannedAction {
        let source = state.path
        let usesCounter = pattern.tokens.contains("counter")
        func name(for counter: Int) throws -> String { try renderer.renderName(pattern, for: state.snapshot, now: now, counter: counter) }
        do {
            var counter = 1
            var newName = try name(for: counter)
            if newName == state.fileName { return PlannedAction(action: action, status: .noChange(L("Nazwa już jest taka.")), source: source) }
            var target = state.folder + "/" + newName
            // `{counter}` szuka najmniejszego wolnego numeru; bez niego kolizja rozstrzyga polityka.
            while usesCounter, (exists(target) || reserved.contains(target)), counter < 10_000 {
                counter += 1
                newName = try name(for: counter)
                target = state.folder + "/" + newName
            }
            if exists(target) || reserved.contains(target) {
                // Zmiana wielkości liter tego samego pliku na dysku bez rozróżniania wielkości to nie kolizja.
                if target.lowercased() != source.lowercased() {
                    switch conflict {
                    case .skip: return PlannedAction(action: action, status: .skipped(L("Plik „\(newName)” już istnieje.")), source: source)
                    case .throwAway:
                        return PlannedAction(action: action, status: .willRun, source: source, note: L("„\(newName)” już jest: ten plik idzie do Kosza"), discardsSource: true)
                    case .replace where exists(target) && !reserved.contains(target):
                        reserved.insert(target)
                        state.path = target
                        return PlannedAction(action: action, status: .willRun, source: source, destination: target,
                                             note: L("zastępuje istniejący plik (stary do Kosza)"), replaces: target)
                    default: target = free(target, reserved: &reserved)
                    }
                }
            }
            reserved.insert(target)
            state.path = target
            return PlannedAction(action: action, status: .willRun, source: source, destination: target)
        } catch {
            return PlannedAction(action: action, status: .blocked("\(error)"), source: source)
        }
    }

    /// Pierwsza wolna ścieżka: ta sama albo z kolejnym numerem (`plik 2.txt`, `plik 3.txt`…).
    private func free(_ path: String, reserved: inout Set<String>) -> String {
        var candidate = path
        var number = 1
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        while exists(candidate) || reserved.contains(candidate), number < 100_000 {
            number += 1
            candidate = folder + "/" + PatternRenderer.numbered(name, number)
        }
        reserved.insert(candidate)
        return candidate
    }

    // MARK: - Archiwa

    static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "7z", "rar", "cpio", "jar"]

    static func isArchive(_ snapshot: FileSnapshot) -> Bool {
        if snapshot.isDirectory { return false }
        return snapshot.contentTypes.contains("public.archive") || archiveExtensions.contains(snapshot.fileExtension.lowercased())
    }

    /// Nazwa folderu na rozpakowane pliki: nazwa archiwum bez rozszerzenia (także `.tar.gz`).
    static func archiveFolderName(_ fileName: String) -> String {
        var base = (fileName as NSString).deletingPathExtension
        if base.lowercased().hasSuffix(".tar") { base = (base as NSString).deletingPathExtension }
        return base.isEmpty ? fileName : base
    }
}

private extension String {
    func nonEmpty(or fallback: String) -> String { isEmpty ? fallback : self }
}
