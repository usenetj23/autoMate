import AutoMateCore
import Foundation

/// Reguła: warunki (drzewo) i uporządkowane akcje. Reguły folderu są sprawdzane od góry; plik obsługuje pierwsza pasująca,
/// a `continueMatching` przekazuje go (już po akcjach) do następnych.
public struct FileRule: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var conditions: ConditionNode
    public var actions: [FileAction]
    public var continueMatching: Bool
    public var note: String?
    /// Części reguły, których ta wersja nie rozumie (nieznany warunek lub akcja, np. z nowszej wersji). Reguła z takimi częściami
    /// jest zablokowana: nie działa, nie da się jej zapisać ani skopiować, żeby jej nie uszkodzić.
    public var blockedReasons: [String]
    /// Oryginalna treść zablokowanej reguły (YAML jednej reguły). Zapis pliku wstawia ją z powrotem bez zmian, więc nowsza
    /// wersja programu nie traci reguły, której ta wersja nie rozumie.
    public var blockedRaw: String?

    public init(
        id: UUID = UUID(), name: String, enabled: Bool = true, conditions: ConditionNode = .always,
        actions: [FileAction], continueMatching: Bool = false, note: String? = nil, blockedReasons: [String] = [],
        blockedRaw: String? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.conditions = conditions
        self.actions = actions
        self.continueMatching = continueMatching
        self.note = note
        self.blockedReasons = blockedReasons
        self.blockedRaw = blockedRaw
    }

    public var isBlocked: Bool { !blockedReasons.isEmpty }

    /// Znacznik w notatce reguły z importu, której część wymagała ręcznej poprawki (zob. `HazelTranslator`).
    public static let importFixMarker = "WYMAGA POPRAWKI"

    /// Import z Hazela zabezpiecza regułę z nieprzetłumaczoną częścią pustą grupą `any` jako **pierwszym** warunkiem korzenia („bramka nigdy”).
    public var hasNeverGate: Bool {
        guard case .group(.all, let children) = conditions, let first = children.first else { return false }
        return first == .group(.any, [])
    }

    /// Reguła z importu, która nadal czeka na poprawkę: znacznik w notatce **i** bramka jeszcze w warunkach. Po zdjęciu bramki informacja przestaje
    /// być prawdziwa, więc nie jest pokazywana (wcześniej notatka wisiała do końca życia reguły).
    public var needsImportFix: Bool { hasNeverGate && (note ?? "").contains(Self.importFixMarker) }

    /// Notatka bez zdania o poprawce, gdy bramki już nie ma (`nil`, gdy po oczyszczeniu nic nie zostaje).
    public var cleanedNote: String? {
        guard let note, note.contains(Self.importFixMarker), !hasNeverGate else { return note }
        let kept = note.components(separatedBy: Self.importFixMarker).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return kept.isEmpty ? nil : kept
    }

    /// Czy reguła potrzebuje nazwy miejsca zdjęcia (warunek `gpsPlace` albo token `{gps.city|area|country}` w akcji).
    public var needsPlaceName: Bool {
        conditions.leaves.contains { $0.attribute == .gpsPlace } || actions.contains { action in
            action.patternTexts.contains { $0.contains("{gps.city}") || $0.contains("{gps.area}") || $0.contains("{gps.country}") }
        }
    }

    /// Ta sama reguła co `other` pod względem treści (nazwa, warunki, akcje, „kontynuuj”), niezależnie od identyfikatora i włączenia.
    /// Nazwy reguł nie są kluczami (jak w Hazelu mogą się powtarzać), więc import odróżnia „już jest” po treści, nie po nazwie.
    public func sameDefinition(as other: FileRule) -> Bool {
        name == other.name && conditions == other.conditions && actions == other.actions && continueMatching == other.continueMatching
    }
    public static let blockedPrefix = L("Reguła zablokowana: ")

    /// Błędy do pokazania przed zapisem. Zablokowana reguła zwraca tylko powód blokady.
    public var problems: [String] {
        if isBlocked { return blockedReasons.map { "\(Self.blockedPrefix)\($0)" } }
        var out: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { out.append(L("Reguła musi mieć nazwę.")) }
        if actions.isEmpty { out.append(L("Reguła „\(name)” nie ma żadnej akcji.")) }
        out += RuleSchema.problems(in: conditions).map { L("Reguła „\(name)”: \($0)") }
        out += actions.compactMap(\.problem).map { L("Reguła „\(name)”: \($0)") }
        return out
    }
}

/// Obserwowany folder z regułami.
public struct WatchedFolder: Identifiable, Equatable, Sendable, Codable {
    public static let recursionLimits: ClosedRange<Int> = 0...8

    public var id: UUID
    public var path: String
    public var enabled: Bool
    /// 0 = tylko pliki bezpośrednio w folderze; N = także podfoldery do N poziomów.
    public var recursionDepth: Int
    /// Tryb podglądu: silnik tylko planuje i zapisuje w historii, niczego nie zmienia. Nowy folder zaczyna z podglądem.
    public var previewOnly: Bool
    /// Grupa (kategoria) folderu na liście; `nil` = bez grupy. Tylko porządkuje listę, nie wpływa na działanie reguł.
    public var group: String?
    public var rules: [FileRule]

    public init(
        id: UUID = UUID(), path: String, enabled: Bool = true, recursionDepth: Int = 0, previewOnly: Bool = true, group: String? = nil,
        rules: [FileRule] = []
    ) {
        self.group = group
        self.id = id
        self.path = path
        self.enabled = enabled
        self.recursionDepth = recursionDepth
        self.previewOnly = previewOnly
        self.rules = rules
    }

    public var problems: [String] {
        var out: [String] = []
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if !(trimmed.hasPrefix("/") || trimmed.hasPrefix("~/")) || trimmed == "/" {
            out.append(L("Folder „\(path)” musi być ścieżką bezwzględną (/… albo ~/…) i nie może być katalogiem głównym."))
        }
        if !Self.recursionLimits.contains(recursionDepth) { out.append(L("Głębokość podfolderów musi mieścić się w zakresie 0…8.")) }
        var seen = Set<UUID>()
        for rule in rules where !seen.insert(rule.id).inserted { out.append(L("Reguła „\(rule.name)” ma powtórzony identyfikator.")) }
        out += rules.flatMap(\.problems)
        return out
    }
}

extension FileRuleSet {
    /// Błędy, które blokują zapis: wszystko poza informacją o regułach zablokowanych (te wracają do pliku bez zmian).
    public var savingProblems: [String] { problems.filter { !$0.hasPrefix(FileRule.blockedPrefix) } }
}

/// Cały zestaw: obserwowane foldery. To odpowiada zawartości `file-rules.yaml`.
public struct FileRuleSet: Equatable, Sendable, Codable {
    public var folders: [WatchedFolder]
    /// Zadeklarowane grupy folderów w kolejności wyświetlania (także puste, jak w Hazelu). Grupa użyta tylko przez folder też się liczy.
    public var groups: [String]

    public init(folders: [WatchedFolder] = [], groups: [String] = []) {
        self.folders = folders
        self.groups = groups
    }

    /// Wszystkie grupy w kolejności: zadeklarowane, potem użyte przez foldery, a niezadeklarowane.
    public var allGroups: [String] {
        var seen = Set<String>()
        return (groups + folders.compactMap(\.group)).filter { seen.insert($0.lowercased()).inserted }
    }

    public var problems: [String] {
        var out: [String] = []
        var seen = Set<String>()
        for folder in folders {
            let key = (folder.path as NSString).standardizingPath.lowercased()
            if !seen.insert(key).inserted { out.append(L("Folder „\(folder.path)” jest dodany więcej niż raz.")) }
        }
        out += folders.flatMap(\.problems)
        return out
    }
}
