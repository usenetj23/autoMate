import AutoMateCore
import Foundation

/// Co zrobić, gdy w miejscu docelowym jest już plik o tej nazwie.
public enum ConflictPolicy: String, CaseIterable, Sendable, Codable {
    /// Dopisz kolejny numer (`plik 2.txt`), jak Finder. Domyślne i jedyne, które nie gubi danych.
    case number
    /// Pomiń akcję dla tego pliku i zapisz to w historii.
    case skip
    /// Zastąp istniejący plik: stary **trafia do Kosza** (odzyskiwalnie), nie jest nadpisywany w miejscu.
    case replace
    /// Wyrzuć nowy plik (do Kosza), gdy w miejscu docelowym jest już plik o tej nazwie.
    case throwAway = "throw_away"
}

/// Dodatkowe opcje przeniesienia i kopii (jak „Options” w Hazelu).
public struct PlacementOptions: Equatable, Hashable, Sendable, Codable {
    /// Gdy w folderze docelowym jest już plik o identycznej treści, wyrzuć nowy plik (do Kosza).
    public var throwAwayDuplicate: Bool
    /// Zachowaj nazwę folderu nadrzędnego pliku: cel to `<cel>/<folder nadrzędny>/<plik>`.
    public var keepParentFolder: Bool
    /// Zachowaj całą ścieżkę pliku względem obserwowanego folderu (podfoldery): cel to `<cel>/<ścieżka względna>/<plik>`.
    public var keepRelativePath: Bool

    public init(throwAwayDuplicate: Bool = false, keepParentFolder: Bool = false, keepRelativePath: Bool = false) {
        self.throwAwayDuplicate = throwAwayDuplicate
        self.keepParentFolder = keepParentFolder
        self.keepRelativePath = keepRelativePath
    }

    public var isDefault: Bool { self == PlacementOptions() }
}

/// Aplikacja, w której akcja „Otwórz” ma otworzyć plik.
public enum OpenTarget: Equatable, Hashable, Sendable, Codable {
    case defaultApp
    case bundleIdentifier(String)
}

public enum ScriptLanguage: String, CaseIterable, Sendable, Codable {
    case shell, appleScript, javaScript
}

/// Treść skryptu: wpisana w regule albo plik (ścieżka bezwzględna lub `~/…`).
public enum ScriptBody: Equatable, Sendable, Codable {
    case inline(String)
    case file(String)
}

/// Skrypt uruchamiany dla pliku: ścieżka pliku jest argumentem 1 (`$1`, `argv[0]`), a środowisko niesie `AUTOMATE_FILE`,
/// `AUTOMATE_FOLDER` (folder, w którym leży plik) i `AUTOMATE_RULE`. Powłoka dotyczy tylko języka `shell`.
public struct ScriptAction: Equatable, Sendable, Codable {
    public static let allowedShells = ["/bin/zsh", "/bin/bash", "/bin/sh"]
    public static let defaultShell = "/bin/zsh"
    public static let maxInlineBytes = 100_000

    public var language: ScriptLanguage
    public var shell: String
    public var body: ScriptBody

    public init(language: ScriptLanguage, shell: String = ScriptAction.defaultShell, body: ScriptBody) {
        self.language = language
        self.shell = shell
        self.body = body
    }

    public var problem: String? {
        if language == .shell, !Self.allowedShells.contains(shell) { return L("Powłoka musi być jedną z: \(Self.allowedShells.joined(separator: ", ")).") }
        switch body {
        case .inline(let text):
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("Skrypt jest pusty.") }
            if text.utf8.count > Self.maxInlineBytes { return L("Skrypt jest za długi (najwyżej \(Self.maxInlineBytes) bajtów): zapisz go w pliku.") }
            return nil
        case .file(let path):
            return path.hasPrefix("/") || path.hasPrefix("~/") ? nil : L("Ścieżka skryptu musi być bezwzględna (/… albo ~/…).")
        }
    }
}

/// Akcja reguły plikowej. Akcje wykonują się po kolei na tym samym pliku (po przeniesieniu kolejne dostają nową ścieżkę).
/// Akcje z kolejnych etapów planu (skrypty, Skróty, Zdjęcia, upload…) dojdą jako nowe przypadki; plik z nieznaną akcją
/// blokuje regułę (`FileRule.blockedReasons`), zamiast ją zgadywać.
public enum FileAction: Equatable, Sendable, Codable {
    case move(destination: FilePattern, conflict: ConflictPolicy, options: PlacementOptions = PlacementOptions())
    case copy(destination: FilePattern, conflict: ConflictPolicy, options: PlacementOptions = PlacementOptions())
    /// Zmiana nazwy (bez zmiany folderu). Wzorzec obejmuje całą nazwę z rozszerzeniem (`{name}.{extension}`).
    case rename(pattern: FilePattern, conflict: ConflictPolicy)
    /// Do Kosza (`trashItem`, odzyskiwalne). Nigdy trwałe usunięcie.
    case trash
    case setColorLabel(ColorLabel)
    case addTags([String])
    case removeTags([String])
    /// Rozpakuj archiwum; bez celu: obok archiwum.
    case unarchive(destination: FilePattern?)
    /// Otwórz plik (domyślną albo wskazaną aplikacją). `bringToFront == false` to `open -g`: aplikacja nie wysuwa się na pierwszy plan
    /// (domyślne w Hazelu); plik reguł bez tego klucza zachowuje dawne zachowanie (na pierwszy plan).
    case open(OpenTarget, bringToFront: Bool = true)
    /// Skrót z aplikacji Skróty (`shortcuts run`): plik trafia do niego jako wejście.
    case runShortcut(name: String)
    case runScript(ScriptAction)
    /// Import pliku do aplikacji Zdjęcia (PhotoKit), opcjonalnie do albumu o tej nazwie. Oryginał zostaje na miejscu.
    case importToPhotos(album: String?)
    /// Przenieś do podfolderu **obok pliku** o nazwie z wzorca (np. `{extension}` albo `{year}/{month}`); brakujące foldery powstają.
    case sortIntoSubfolder(FilePattern)
    /// **Trwałe usunięcie (nieodwracalne)** elementu, który już leży w Koszu (`~/.Trash`, `/Volumes/…/.Trashes/…`). Poza Koszem plan jest
    /// zablokowany, a wykonawca sprawdza to jeszcze raz tuż przed usunięciem.
    case deleteFromTrash
    /// Pozostałe akcje z menu Hazela (zob. `SystemAction`).
    case system(SystemAction)

    /// Teksty z tokenami używane przez akcję (do wykrywania, czego potrzebuje).
    public var patternTexts: [String] {
        switch self {
        case .move(let p, _, _), .copy(let p, _, _): [p.raw]
        case .rename(let p, _), .sortIntoSubfolder(let p): [p.raw]
        case .unarchive(let p): p.map { [$0.raw] } ?? []
        case .system(.makeAlias(let p)): p.map { [$0.raw] } ?? []
        case .system(.syncTo(let p)): [p.raw]
        case .system(.notify(let t, let b)): [t, b]
        default: []
        }
    }

    public var kindName: String {
        switch self {
        case .move: "move"
        case .copy: "copy"
        case .rename: "rename"
        case .trash: "trash"
        case .setColorLabel: "setColorLabel"
        case .addTags: "addTags"
        case .removeTags: "removeTags"
        case .unarchive: "unarchive"
        case .open: "open"
        case .runShortcut: "runShortcut"
        case .runScript: "runScript"
        case .importToPhotos: "importToPhotos"
        case .sortIntoSubfolder: "sortIntoSubfolder"
        case .deleteFromTrash: "deleteFromTrash"
        case .system(let action): action.kindName
        }
    }

    /// Błąd konfiguracji akcji albo `nil`.
    public var problem: String? {
        switch self {
        case .move(let destination, _, _), .copy(let destination, _, _):
            return destination.destinationProblem
        case .rename(let pattern, _):
            return pattern.nameProblem
        case .trash, .deleteFromTrash:
            return nil
        case .system(let action):
            return action.problem
        case .setColorLabel(let label):
            return label.isValid ? nil : L("Kolor etykiety musi mieścić się w zakresie 0…7.")
        case .addTags(let tags), .removeTags(let tags):
            return Self.tagsProblem(tags)
        case .unarchive(let destination):
            return destination?.destinationProblem
        case .open(let target, _):
            if case .bundleIdentifier(let id) = target, id.trimmingCharacters(in: .whitespaces).isEmpty {
                return L("Podaj identyfikator aplikacji do otwarcia pliku.")
            }
            return nil
        case .runShortcut(let name):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return L("Podaj nazwę Skrótu.") }
            if trimmed.hasPrefix("-") { return L("Nazwa Skrótu nie może zaczynać się od „-”.") }
            if name.contains(where: { $0 == "\n" || $0 == "\r" }) || name.count > 200 { return L("Nazwa Skrótu jest niepoprawna.") }
            return nil
        case .runScript(let script):
            return script.problem
        case .sortIntoSubfolder(let pattern):
            if pattern.raw.trimmingCharacters(in: .whitespaces).isEmpty { return L("Podaj nazwę podfolderu.") }
            if pattern.raw.hasPrefix("/") || pattern.raw.hasPrefix("~") { return L("Podfolder ma być ścieżką względną (bez / na początku i bez ~): „\(pattern.raw)”.") }
            return FilePattern("/x/" + pattern.raw).destinationProblem
        case .importToPhotos(let album):
            guard let album else { return nil }
            if album.trimmingCharacters(in: .whitespaces).isEmpty { return L("Nazwa albumu nie może być pusta (zostaw bez albumu albo ją podaj).") }
            return album.contains(where: { $0 == "\n" || $0 == "\r" }) || album.count > 200 ? L("Nazwa albumu jest niepoprawna.") : nil
        }
    }

    /// Tagi Findera: niepuste, bez znaków nowej linii i bez przecinka (rozdziela listę w interfejsie).
    static func tagsProblem(_ tags: [String]) -> String? {
        if tags.isEmpty { return L("Podaj co najmniej jeden tag.") }
        for tag in tags {
            if tag.trimmingCharacters(in: .whitespaces).isEmpty { return L("Tag nie może być pusty.") }
            if tag.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "," }) { return L("Tag „\(tag)” zawiera niedozwolony znak (nowa linia albo przecinek).") }
        }
        return nil
    }
}

/// Czy ścieżka wskazuje element **wewnątrz** Kosza (a nie sam Kosz). Czysta logika; wykonawca dodatkowo rozwiązuje dowiązania w folderze nadrzędnym.
/// Element leżący w prawdziwym Koszu: `~/.Trash/…` bieżącego użytkownika albo `.Trashes/<uid>/…` w katalogu głównym wolumenu
/// (`/` lub `/Volumes/<dysk>`). Folder o nazwie `.Trash` gdzie indziej to zwykły folder i nie może być trwale kasowany.
public enum TrashLocation {
    public static func contains(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let parts = (path as NSString).standardizingPath.split(separator: "/").map(String.init)
        // katalog domowy zapisany wprost i po rozwiązaniu dowiązań (`/var` → `/private/var`)
        for root in Set([(home as NSString).standardizingPath, (home as NSString).resolvingSymlinksInPath]) {
            let homeParts = root.split(separator: "/").map(String.init)
            if parts.count > homeParts.count + 1, Array(parts.prefix(homeParts.count)) == homeParts, parts[homeParts.count] == ".Trash" {
                return true                                                           // ~/.Trash/element
            }
        }
        let volumeRoot = parts.first == "Volumes" ? 2 : 0                             // /Volumes/<dysk>/.Trashes albo /.Trashes
        return parts.count > volumeRoot + 2 && parts[volumeRoot] == ".Trashes"         // .Trashes/<uid>/element
    }
}
