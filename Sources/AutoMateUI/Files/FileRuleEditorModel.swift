import AutoMateCore
import AutoMateFiles
import Foundation
import Observation

/// Szkic jednej reguły plikowej: drzewo warunków sterowane schematem `RuleSchema`, lista akcji, walidacja i wykrywanie zmian.
/// Widok nie ma żadnej logiki: wszystko, co robi użytkownik, to wywołanie metody tego modelu.
///
/// Zasady: korzeń warunków jest zawsze grupą (puste `all` = „zawsze”); zmiana atrybutu albo operatora daje zawsze poprawną parę
/// operator + wartość (nigdy stan, którego edytor nie umiałby pokazać); **reguła zablokowana** (nieznana tej wersji część) jest tylko do
/// odczytu, żeby jej nie uszkodzić; bramka „nigdy” z importu z Hazela jest rozpoznawana i da się ją usunąć jednym ruchem.
@MainActor @Observable
public final class FileRuleEditorModel {
    public private(set) var draft: FileRule
    public let isNew: Bool
    @ObservationIgnored private var original: FileRule
    @ObservationIgnored private let existingNames: Set<String>
    @ObservationIgnored private let folderPath: String
    @ObservationIgnored private let recursionDepth: Int
    @ObservationIgnored private let now: () -> Date

    public init(
        rule: FileRule?, existingNames: Set<String>, folderPath: String, recursionDepth: Int, now: @escaping () -> Date = Date.init
    ) {
        var start = rule ?? FileRule(name: "", conditions: .group(.all, []), actions: [])
        start.conditions = Self.rooted(start.conditions)
        self.draft = start
        self.original = start
        self.isNew = rule == nil
        self.existingNames = Set(existingNames.map(Self.key))
        self.folderPath = folderPath
        self.recursionDepth = recursionDepth
        self.now = now
    }

    public var isReadOnly: Bool { original.isBlocked }

    /// Po udanym zapisie szkic staje się stanem „zapisanym”: koniec fałszywych niezapisanych zmian.
    public func markSaved() { original = draft }
    public var hasChanges: Bool { draft != original }
    public var canSave: Bool { !isReadOnly && hasChanges && errors.isEmpty }
    public func result() -> FileRule {
        var rule = draft
        rule.note = rule.cleanedNote                                           // zapis czyści nieaktualne „WYMAGA POPRAWKI”
        return rule
    }

    // MARK: - Nazwa i właściwości

    public func setName(_ name: String) { mutate { $0.name = name } }
    public func setEnabled(_ enabled: Bool) { mutate { $0.enabled = enabled } }
    public func setContinueMatching(_ value: Bool) { mutate { $0.continueMatching = value } }
    public func setNote(_ note: String) { mutate { $0.note = note.isEmpty ? nil : note } }

    // MARK: - Warunki

    public func node(at path: [Int]) -> ConditionNode? { Self.node(draft.conditions, path) }

    public func setGroupMode(at path: [Int], _ mode: GroupMode) {
        mutateNode(at: path) { node in
            guard case .group(_, let children) = node else { return node }
            return .group(mode, children)
        }
    }

    public func addCondition(at groupPath: [Int]) {
        mutateNode(at: groupPath) { node in
            guard case .group(let mode, let children) = node else { return node }
            return .group(mode, children + [.leaf(Self.defaultCondition(.name, now()))])
        }
    }

    /// „+” w wierszu: nowy warunek **bezpośrednio pod** wskazanym węzłem, na tym samym poziomie drzewa (jak w Hazelu).
    public func insertCondition(after path: [Int]) {
        insertNode(.leaf(Self.defaultCondition(.name, now())), after: path)
    }

    public func insertGroup(after path: [Int]) {
        insertNode(.group(.all, []), after: path)
    }

    private func insertNode(_ node: ConditionNode, after path: [Int]) {
        guard let index = path.last else { return }
        mutateNode(at: Array(path.dropLast())) { parent in
            guard case .group(let mode, var children) = parent, children.indices.contains(index) else { return parent }
            children.insert(node, at: index + 1)
            return .group(mode, children)
        }
    }

    public func addGroup(at groupPath: [Int]) {
        mutateNode(at: groupPath) { node in
            guard case .group(let mode, let children) = node else { return node }
            return .group(mode, children + [.group(.all, [])])
        }
    }

    /// Korzenia nie da się usunąć (opróżnij go, usuwając dzieci); zła ścieżka nic nie robi.
    public func removeNode(at path: [Int]) {
        guard let last = path.last else { return }
        mutateNode(at: Array(path.dropLast())) { node in
            guard case .group(let mode, var children) = node, children.indices.contains(last) else { return node }
            children.remove(at: last)
            return .group(mode, children)
        }
    }

    public func setAttribute(at path: [Int], _ attribute: FileAttribute) {
        mutateLeaf(at: path) { old in
            var new = Self.defaultCondition(attribute, now())
            new.negated = old.negated
            if attribute == .other { new.key = old.attribute == .other ? old.key : "" }
            if attribute == .contentField || attribute == .customField {
                // nazwa pola przechodzi między „treść zawiera pole” i „pole z treści”; domyślna to „pole”
                new.key = (old.attribute == .contentField || old.attribute == .customField) ? old.key : L("pole")
            }
            return new
        }
    }

    public func setOperator(at path: [Int], _ op: ConditionOperator) {
        mutateLeaf(at: path) { old in
            guard let kind = RuleSchema.valueKind(of: old.attribute, op) else { return old }
            let sameKind = RuleSchema.valueKind(of: old.attribute, old.op) == kind
            return Condition(old.attribute, op, sameKind ? old.value : Self.defaultValue(kind, now()), negated: old.negated, key: old.key)
        }
    }

    /// Klucz atrybutu Spotlight dla warunku „Inny atrybut…”.
    public func setKey(at path: [Int], _ key: String) { mutateLeaf(at: path) { var c = $0; c.key = key; return c } }

    public func setNegated(at path: [Int], _ negated: Bool) { mutateLeaf(at: path) { var c = $0; c.negated = negated; return c } }
    public func setText(at path: [Int], _ text: String) { setValue(at: path, .text(text)) }
    public func setDate(at path: [Int], _ date: Date) { setValue(at: path, .date(date)) }

    /// Liczba (rozmiar w bajtach, numer etykiety): ujemne wartości są przycinane do zera.
    public func setNumber(at path: [Int], _ number: Int64) { setValue(at: path, .number(max(0, number))) }

    /// Punkt i promień warunku „leży w promieniu” (współrzędne przycinane do zakresu, promień do 1 m…20 000 km).
    public func setLocation(at path: [Int], latitude: Double, longitude: Double, radiusMeters: Double) {
        setValue(at: path, .location(latitude: min(max(latitude, -90), 90), longitude: min(max(longitude, -180), 180),
                                     radiusMeters: min(max(radiusMeters, 1), 20_000_000)))
    }

    public func setDuration(at path: [Int], amount: Int, unit: RelativeUnit) {
        let limits = RelativeDuration.amountLimits
        setValue(at: path, .duration(RelativeDuration(amount: min(max(amount, limits.lowerBound), limits.upperBound), unit: unit)))
    }

    public func operators(at path: [Int]) -> [OperatorSpec] {
        guard case .leaf(let condition)? = node(at: path) else { return [] }
        return RuleSchema.operators(for: condition.attribute)
    }

    // MARK: - Bramka „nigdy” z importu

    /// Import z Hazela zabezpiecza regułę z nieprzetłumaczoną częścią pustą grupą `any` jako **pierwszym** warunkiem korzenia.
    public var hasNeverGate: Bool { draft.hasNeverGate }

    public func removeNeverGate() {
        guard hasNeverGate else { return }
        removeNode(at: [0])
        mutate { $0.note = $0.cleanedNote }                                   // bramki nie ma, więc zdanie „WYMAGA POPRAWKI” przestaje być prawdziwe
    }

    /// Notatka do pokazania w formularzu: bez nieaktualnej informacji o poprawce.
    public var displayNote: String? { draft.cleanedNote }

    // MARK: - Akcje

    public struct ActionKind: Identifiable, Sendable { public let id: String; public let title: String }

    /// Akcje pogrupowane jak w menu Hazela (grupy oddzielone kreską).
    public static let actionGroups: [[ActionKind]] = [
        [ActionKind(id: "move", title: L("Przenieś do folderu")), ActionKind(id: "copy", title: "Kopiuj do folderu"),
         ActionKind(id: "rename", title: L("Zmień nazwę")), ActionKind(id: "subfolder", title: L("Sortuj do podfolderu"))],
        [ActionKind(id: "add_tags", title: L("Dodaj tagi")), ActionKind(id: "remove_tags", title: L("Usuń tagi")),
         ActionKind(id: "color", title: L("Ustaw kolor etykiety")), ActionKind(id: "comment", title: L("Dodaj komentarz")),
         ActionKind(id: "hide_extension", title: L("Ukryj lub pokaż rozszerzenie")), ActionKind(id: "lock", title: L("Zablokuj lub odblokuj"))],
        [ActionKind(id: "archive", title: L("Spakuj (zip)")), ActionKind(id: "unarchive", title: L("Rozpakuj"))],
        [ActionKind(id: "open", title: "Otwórz"), ActionKind(id: "show_in_finder", title: L("Pokaż w Finderze")), ActionKind(id: "alias", title: L("Utwórz alias"))],
        [ActionKind(id: "import_music", title: L("Importuj do Muzyki")), ActionKind(id: "photos", title: L("Importuj do Zdjęć")),
         ActionKind(id: "import_tv", title: L("Importuj do TV"))],
        [ActionKind(id: "shortcut", title: L("Uruchom Skrót")), ActionKind(id: "script", title: L("Uruchom skrypt (powłoka, AppleScript, JavaScript)")),
         ActionKind(id: "automator", title: L("Uruchom workflow Automatora"))],
        [ActionKind(id: "sync", title: L("Synchronizuj do folderu")), ActionKind(id: "upload", title: L("Wyślij na serwer (curl, ~/.netrc)"))],
        [ActionKind(id: "run_rules_on_contents", title: L("Uruchom reguły na zawartości folderu")), ActionKind(id: "pause", title: L("Pauza")),
         ActionKind(id: "ignore", title: L("Ignoruj plik"))],
        [ActionKind(id: "notify", title: L("Wyświetl powiadomienie"))],
        [ActionKind(id: "trash", title: L("Przenieś do Kosza")), ActionKind(id: "delete_from_trash", title: L("Usuń trwale z Kosza"))],
    ]

    public static var actionKinds: [ActionKind] { actionGroups.flatMap { $0 } }

    /// Identyfikator rodzaju akcji (do tytułu w wierszu).
    public static func kindID(of action: FileAction) -> String? {
        switch action {
        case .move: "move"
        case .copy: "copy"
        case .rename: "rename"
        case .trash: "trash"
        case .deleteFromTrash: "delete_from_trash"
        case .setColorLabel: "color"
        case .addTags: "add_tags"
        case .removeTags: "remove_tags"
        case .unarchive: "unarchive"
        case .open: "open"
        case .runShortcut: "shortcut"
        case .runScript: "script"
        case .importToPhotos: "photos"
        case .sortIntoSubfolder: "subfolder"
        case .system(let system):
            switch system {
            case .addComment: "comment"
            case .setExtensionHidden: "hide_extension"
            case .setLocked: "lock"
            case .archive: "archive"
            case .showInFinder: "show_in_finder"
            case .makeAlias: "alias"
            case .importToMusic: "import_music"
            case .importToTV: "import_tv"
            case .runAutomator: "automator"
            case .pause: "pause"
            case .notify: "notify"
            case .ignore: "ignore"
            case .syncTo: "sync"
            case .upload: "upload"
            case .runRulesOnContents: "run_rules_on_contents"
            }
        }
    }

    public func addAction(kindID: String) {
        guard let action = Self.startingAction(kindID) else { return }
        mutate { $0.actions.append(action) }
    }

    public func replaceAction(at index: Int, _ action: FileAction) {
        mutate { if $0.actions.indices.contains(index) { $0.actions[index] = action } }
    }

    public func removeAction(at index: Int) {
        mutate { if $0.actions.indices.contains(index) { $0.actions.remove(at: index) } }
    }

    public func moveAction(from: Int, to: Int) {
        mutate { rule in
            guard rule.actions.indices.contains(from) else { return }
            let action = rule.actions.remove(at: from)
            rule.actions.insert(action, at: min(max(to, 0), rule.actions.count))
        }
    }

    private static func startingAction(_ id: String) -> FileAction? {
        switch id {
        case "move": .move(destination: FilePattern("~/"), conflict: .number)
        case "copy": .copy(destination: FilePattern("~/"), conflict: .number)
        case "rename": .rename(pattern: FilePattern("{name}.{extension}"), conflict: .number)
        case "trash": .trash
        case "delete_from_trash": .deleteFromTrash
        case "color": .setColorLabel(ColorLabel(5))
        case "add_tags": .addTags(["tag"])
        case "remove_tags": .removeTags(["tag"])
        case "unarchive": .unarchive(destination: nil)
        case "open": .open(.defaultApp, bringToFront: false)
        case "shortcut": .runShortcut(name: L("Nazwa Skrótu"))
        case "script": .runScript(ScriptAction(language: .shell, body: .inline("echo \"$1\"")))
        case "photos": .importToPhotos(album: nil)
        case "subfolder": .sortIntoSubfolder(FilePattern("{extension}"))
        case "comment": .system(.addComment(""))
        case "hide_extension": .system(.setExtensionHidden(true))
        case "lock": .system(.setLocked(true))
        case "archive": .system(.archive)
        case "show_in_finder": .system(.showInFinder)
        case "alias": .system(.makeAlias(destination: nil))
        case "import_music": .system(.importToMusic)
        case "import_tv": .system(.importToTV)
        case "automator": .system(.runAutomator(path: L("~/Library/Services/Nazwa.workflow")))
        case "pause": .system(.pause(seconds: 5))
        case "notify": .system(.notify(title: "autoMate", body: "{fileName}"))
        case "ignore": .system(.ignore)
        case "sync": .system(.syncTo(destination: FilePattern(L("~/Synchronizacja"))))
        case "upload": .system(.upload(url: "https://serwer.example/katalog/"))
        case "run_rules_on_contents": .system(.runRulesOnContents)
        default: nil
        }
    }

    // MARK: - Walidacja

    /// Błędy blokujące zapis.
    public var errors: [String] {
        var out: [String] = []
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { out.append(L("Podaj nazwę reguły.")) }
        out += draft.problems.filter { !($0.contains(L("musi mieć nazwę")) && name.isEmpty) }
        return out
    }

    /// Uwagi, które nie blokują zapisu.
    public var warnings: [String] {
        guard recursionDepth > 0 else { return [] }
        let folder = Self.standard(folderPath)
        return draft.actions.compactMap { action in
            guard case .move(let pattern, _, _) = action, !pattern.raw.contains("{") else {
                if case .copy(let pattern, _, _) = action, !pattern.raw.contains("{"), Self.isInside(Self.standard(pattern.raw), folder) {
                    return L("Cel kopii leży w obserwowanym folderze: grozi pętlą (kopia byłaby ponownie przetwarzana).")
                }
                return nil
            }
            return Self.isInside(Self.standard(pattern.raw), folder) ? L("Cel przeniesienia leży w obserwowanym folderze: grozi pętlą (plik wracałby pod reguły).") : nil
        }
    }

    // MARK: - Wnętrze

    private func mutate(_ change: (inout FileRule) -> Void) {
        guard !isReadOnly else { return }
        var copy = draft
        change(&copy)
        draft = copy
    }

    private func mutateNode(at path: [Int], _ transform: (ConditionNode) -> ConditionNode) {
        mutate { rule in
            guard let updated = Self.replacing(rule.conditions, at: path, transform),
                  updated.depth <= ConditionNode.maxDepth else { return }                  // za głębokie zagnieżdżenie: bez zmiany
            rule.conditions = updated
        }
    }

    private func mutateLeaf(at path: [Int], _ transform: (Condition) -> Condition) {
        mutateNode(at: path) { node in
            guard case .leaf(let condition) = node else { return node }
            return .leaf(transform(condition))
        }
    }

    private func setValue(at path: [Int], _ value: ConditionValue) {
        mutateLeaf(at: path) { Condition($0.attribute, $0.op, value, negated: $0.negated, key: $0.key) }
    }

    private static func node(_ root: ConditionNode, _ path: [Int]) -> ConditionNode? {
        guard let first = path.first else { return root }
        guard case .group(_, let children) = root, children.indices.contains(first) else { return nil }
        return node(children[first], Array(path.dropFirst()))
    }

    private static func replacing(_ node: ConditionNode, at path: [Int], _ transform: (ConditionNode) -> ConditionNode) -> ConditionNode? {
        guard let first = path.first else { return transform(node) }
        guard case .group(let mode, var children) = node, children.indices.contains(first),
              let updated = replacing(children[first], at: Array(path.dropFirst()), transform) else { return nil }
        children[first] = updated
        return .group(mode, children)
    }

    private static func rooted(_ node: ConditionNode) -> ConditionNode {
        if case .group = node { return node }
        return .group(.all, [node])
    }

    private static func defaultCondition(_ attribute: FileAttribute, _ now: Date) -> Condition {
        let operators = RuleSchema.operators(for: attribute)
        // „zawiera” to najczęstszy wybór dla tekstu; dla pozostałych atrybutów pierwszy operator schematu
        guard let chosen = operators.first(where: { $0.op == .contains }) ?? operators.first else { return Condition(attribute, .equals) }
        return Condition(attribute, chosen.op, defaultValue(chosen.value, now), key: attribute == .other ? "" : (attribute == .contentField || attribute == .customField ? L("pole") : nil))
    }

    private static func defaultValue(_ kind: ValueKind, _ now: Date) -> ConditionValue {
        switch kind {
        case .none: .none
        case .text: .text("")
        case .size: .number(1_048_576)
        case .colorLabel: .number(0)
        case .duration: .duration(RelativeDuration(amount: 7, unit: .day))
        case .date: .date(now)
        case .count: .number(0)
        case .location: .location(latitude: 52.2297, longitude: 21.0122, radiusMeters: 5_000)
        case .timeOfDay: .number(9 * 60)
        case .script: .text("exit 0")
        }
    }

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces).lowercased() }

    private static func standard(_ path: String) -> String { ((path as NSString).expandingTildeInPath as NSString).standardizingPath }

    private static func isInside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
}
