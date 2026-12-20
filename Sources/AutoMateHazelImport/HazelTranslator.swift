import AutoMateCore
import AutoMateFiles
import Foundation

/// Uwaga z importu: `info` to przybliżenie, które niczego nie blokuje; `blocking` to część reguły, której nie umiemy przetłumaczyć.
public struct HazelImportNote: Equatable, Sendable {
    public enum Severity: Equatable, Sendable { case info, blocking }
    public var rule: String
    public var severity: Severity
    public var message: String
}

public struct HazelImportResult: Equatable, Sendable {
    public var rules: [FileRule]
    public var notes: [HazelImportNote]
    /// Identyfikatory reguł Hazela (`identifier`) dla reguł z tego wyniku; potrzebne do odczytu stanu „włączona” z `.hazellocalrulesdb`.
    public var hazelIDs: [UUID: String] = [:]
    /// Reguły z nieprzetłumaczalną częścią (wyłączone, za bramką „nigdy”, czekają na ręczną poprawkę).
    public var blockedRuleIDs: Set<UUID> = []
    public var needsAttention: Int { blockedRuleIDs.count }

    public init(rules: [FileRule], notes: [HazelImportNote], hazelIDs: [UUID: String] = [:], blockedRuleIDs: Set<UUID> = []) {
        self.rules = rules; self.notes = notes; self.hazelIDs = hazelIDs; self.blockedRuleIDs = blockedRuleIDs
    }

    /// Stosuje stan „włączona” z Hazela (`active` z `.hazellocalrulesdb`): reguła wyłączona w Hazelu zostaje wyłączona, włączona zostaje włączona.
    /// Reguły z nieprzetłumaczalną częścią zostają wyłączone zawsze. Brak wpisu = włączona (domyślne w Hazelu).
    public func applying(active: [String: Bool]) -> HazelImportResult {
        var copy = self
        for index in copy.rules.indices where !blockedRuleIDs.contains(copy.rules[index].id) {
            if let hazelID = hazelIDs[copy.rules[index].id] { copy.rules[index].enabled = active[hazelID] ?? true }
        }
        return copy
    }
}

public enum HazelImportError: Error, Equatable { case notAHazelRuleSet }

/// Tłumaczy reguły Hazela (`HazelRuleSet` z dekodera `KeyedArchive`) na model `AutoMateFiles`.
///
/// **Nigdy nie zgaduje.** Reguła z jakąkolwiek nieprzetłumaczalną częścią (warunek, akcja) jest importowana **wyłączona** i
/// zabezpieczona bramką „nigdy” (pusta grupa `any` jako pierwszy warunek `all`), więc nawet po przypadkowym włączeniu nic nie zrobi,
/// dopóki użytkownik jej nie poprawi. Przybliżenia, które niczego nie psują (np. odrzucanie duplikatów zastąpione numerowaniem),
/// są tylko notatkami `info`. Autoryzacja kasowania nie przechodzi: Kosz zostaje Koszem, a nadpisywania nie ma.
public struct HazelTranslator: Sendable {
    /// Identyfikator pakietu aplikacji z jej ścieżki (do akcji „Otwórz w aplikacji”); wstrzykiwany w testach.
    public var appBundleID: @Sendable (String) -> String?
    /// Tekst skompilowanego AppleScriptu (domyślnie OSAKit); wstrzykiwany w testach.
    public var decompile: @Sendable (Data) -> String?

    public init(
        appBundleID: @escaping @Sendable (String) -> String? = { Bundle(path: $0)?.bundleIdentifier },
        decompile: @escaping @Sendable (Data) -> String? = { OSADecompiler.source(of: $0) }
    ) {
        self.appBundleID = appBundleID
        self.decompile = decompile
    }

    public static let placeholderTag = "hazel-do-poprawy"

    public func translate(_ archive: ArchiveValue) throws -> HazelImportResult {
        guard archive.className == "HazelRuleSet", let list = archive["rules"]?.arrayValue else { throw HazelImportError.notAHazelRuleSet }
        var rules: [FileRule] = []
        var notes: [HazelImportNote] = []
        var ids: [UUID: String] = [:]
        var blocked = Set<UUID>()
        for item in list {
            var draft = Draft(name: Self.name(of: item))
            let rule = translate(rule: item, &draft)
            rules.append(rule)
            notes += draft.notes
            if let hazelID = item["identifier"]?.stringValue { ids[rule.id] = hazelID }
            if draft.isBlocked { blocked.insert(rule.id) }
        }
        return HazelImportResult(rules: rules, notes: notes, hazelIDs: ids, blockedRuleIDs: blocked)
    }

    // MARK: - Reguła

    private struct Draft {
        var name: String
        var notes: [HazelImportNote] = []
        var isBlocked: Bool { notes.contains { $0.severity == .blocking } }
        mutating func info(_ message: String) { notes.append(HazelImportNote(rule: name, severity: .info, message: message)) }
        mutating func block(_ message: String) { notes.append(HazelImportNote(rule: name, severity: .blocking, message: message)) }
    }

    private static func name(of rule: ArchiveValue) -> String {
        let raw = rule["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? L("Reguła bez nazwy") : raw
    }

    private func translate(rule: ArchiveValue, _ draft: inout Draft) -> FileRule {
        var conditions = conditionTree(rule, &draft)
        var (actions, continues) = actionList(rule, &draft)
        var enabled = true
        var noteLines = [L("Import z Hazela.")]
        if let hazelNote = rule["note"]?.stringValue, !hazelNote.isEmpty { noteLines.append(L("Notatka z Hazela: \(hazelNote)")) }
        if draft.isBlocked {
            enabled = false
            conditions = .group(.all, [.group(.any, []), conditions])                 // bramka „nigdy”: pusta grupa `any` nie pasuje
            if actions.isEmpty { actions = [.addTags([Self.placeholderTag])] }        // reguła bez akcji nie przejdzie walidacji zapisu
            noteLines.append(L("WYMAGA POPRAWKI (wyłączona, bramka „nigdy”): ")
                + draft.notes.filter { $0.severity == .blocking }.map(\.message).joined(separator: "; "))
        }
        return FileRule(
            name: draft.name, enabled: enabled, conditions: conditions, actions: actions, continueMatching: continues,
            note: noteLines.joined(separator: " "))
    }

    // MARK: - Warunki

    private func conditionTree(_ rule: ArchiveValue, _ draft: inout Draft) -> ConditionNode {
        let criteria = rule["criteria"]?.arrayValue ?? []
        let nodes = criteria.compactMap { condition($0, &draft) }
        let mode: GroupMode
        switch rule["predicateType"]?.intValue {
        case 2: mode = .any
        case 0: mode = .none
        default: mode = .all
        }
        guard !criteria.isEmpty else { return .always }
        let tree: ConditionNode = nodes.count == 1 && mode == .all ? nodes[0] : .group(mode, nodes)
        if tree.depth > ConditionNode.maxDepth {                                  // zbyt głębokie drzewo (też z złośliwego pliku): bez rozwijania dalej
            draft.block(L("warunki są zagnieżdżone głębiej niż \(ConditionNode.maxDepth) poziomów"))
            return .group(.all, [])
        }
        return tree
    }

    private func condition(_ value: ArchiveValue, _ draft: inout Draft) -> ConditionNode? {
        switch value.className {
        case "NSTruePredicate":
            return .always
        case "NSCompoundPredicate":
            return compound(value, &draft)
        case "NSComparisonPredicate":
            return comparison(value, &draft)
        default:
            draft.block(L("nieznany rodzaj warunku „\(value.className ?? "?")”"))
            return nil
        }
    }

    private func compound(_ value: ArchiveValue, _ draft: inout Draft) -> ConditionNode? {
        let mode: GroupMode
        switch value["NSCompoundPredicateType"]?.intValue {
        case 0: mode = .none
        case 2: mode = .any
        default: mode = .all
        }
        let subs = (value["NSSubpredicates"]?.arrayValue ?? []).map { condition($0, &draft) }
        guard subs.allSatisfy({ $0 != nil }) else { return nil }
        return .group(mode, subs.compactMap { $0 })
    }

    private func comparison(_ value: ArchiveValue, _ draft: inout Draft) -> ConditionNode? {
        let key = Self.keyPath(value["NSLeftExpression"]) ?? "?"
        let oper = value["NSPredicateOperator"]
        let selector = oper?["NSSelectorName"]?.stringValue
        let type = oper?["NSOperatorType"]?.intValue
        let right = value["NSRightExpression"]
        let constant = right?["NSConstantValue"]
        let rightKey = right?.className == "NSKeyPathExpression" ? Self.keyPath(right) : nil

        func leaf(_ attribute: FileAttribute, _ op: ConditionOperator, _ operand: ConditionValue = .none, negated: Bool = false) -> ConditionNode {
            .leaf(Condition(attribute, op, operand, negated: negated))
        }
        func unsupported(_ why: String) -> ConditionNode? {
            draft.block(L("warunek „\(key)” \(why)"))
            return nil
        }

        switch key {
        case "displayExtensions":
            guard type == 4, let text = constant?.stringValue else { return unsupported(L("w tej postaci nie jest obsługiwany")) }
            return leaf(.fileExtension, .equals, .text(text))
        case "displayName":
            guard let text = constant?.stringValue, type == 4 || type == 5 else { return unsupported(L("w tej postaci nie jest obsługiwany")) }
            return leaf(.fileName, .equals, .text(text), negated: type == 5)
        case "displayBasename":
            guard selector == "hazelContainsObject:", let text = constant?.stringValue else { return unsupported(L("(\(selector ?? "operator \(type ?? -1)")) nie jest obsługiwany")) }
            return leaf(.name, .contains, .text(text))
        case "typeObject":
            guard selector == "isType:", let text = constant?.stringValue else { return unsupported(L("nie jest obsługiwany")) }
            guard let uti = Self.uti(forKind: text) else { return unsupported(L("ma nieznany rodzaj „\(text)”")) }
            return leaf(.kind, .conformsTo, .text(uti))
        case "tags":
            return tagCondition(selector, constant, &draft)
        case "dateAdded", "dateCreated", "dateMatched", "dateModified", "dateLastModified", "dateLastOpened":
            let attribute: FileAttribute = switch key {
            case "dateAdded": .dateAdded
            case "dateCreated": .dateCreated
            case "dateMatched": .dateLastMatched
            case "dateModified", "dateLastModified": .dateModified
            default: .dateLastOpened
            }
            if selector == "hazelIsInTheLast:" {
                guard let constant, let duration = Self.duration(constant) else { return unsupported(L("ma niezrozumiały okres")) }
                return leaf(attribute, .inLast, .duration(duration))
            }
            if type == 2, rightKey == "dateMatched", attribute == .dateAdded { return leaf(.dateAdded, .isAfterLastMatched) }
            if type == 4, rightKey == "today" { return leaf(attribute, .isToday) }
            // „po dacie ostatniego dopasowania” obsługują tylko atrybuty pliku; sama data ostatniego dopasowania ma „jest puste” w schemacie
            return unsupported(L("w tej postaci nie jest obsługiwany"))
        case "labelColor":
            guard type == 4, let number = constant?.intValue else { return unsupported(L("w tej postaci nie jest obsługiwany")) }
            return leaf(.colorLabel, .equals, .number(number))
        default:
            return unsupported(L("nie jest obsługiwany"))
        }
    }

    /// Tagi: nazwa tagu musi pasować w całości (Hazel dopasowuje fragmenty nazw tagów; przy zwykłych nazwach różnica jest bez znaczenia).
    private func tagCondition(_ selector: String?, _ constant: ArchiveValue?, _ draft: inout Draft) -> ConditionNode? {
        func tag(_ text: String) -> ConditionNode { .leaf(Condition(.tags, .contains, .text(text))) }
        if selector == "hazelContainsObjectThatContainsObject:", let text = constant?.stringValue {
            draft.info(L("tag „\(text)”: dopasowanie całej nazwy tagu (Hazel dopasowuje też fragment nazwy)"))
            return tag(text)
        }
        if selector == "hazelContainsObjects:", let list = constant?.arrayValue?.compactMap(\.stringValue), !list.isEmpty {
            return list.count == 1 ? tag(list[0]) : .group(.all, list.map(tag))
        }
        draft.block(L("warunek „tags” w tej postaci nie jest obsługiwany"))
        return nil
    }

    private static func keyPath(_ expression: ArchiveValue?) -> String? {
        guard let expression else { return nil }
        if let first = expression["NSArguments"]?.arrayValue?.first, let path = first["NSKeyPath"]?.stringValue { return path }
        return expression["NSKeyPath"]?.stringValue
    }

    /// Cele, do których cudzy plik reguł nie powinien kopiować ani przenosić plików (trwały dostęp: LaunchAgents, `~/.ssh`, profile powłoki…).
    static func isProtectedDestination(_ raw: String) -> Bool {
        let home = NSHomeDirectory()
        let path = ((raw as NSString).expandingTildeInPath as NSString).standardizingPath
        let systemPrefixes = ["/Library", "/System", "/etc", "/usr", "/bin", "/sbin", "/private", "/var", "/opt"]
        if systemPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        // `~/Library` jest chronione (LaunchAgents, Preferences…), ale dyski chmurowe (OneDrive, Google Drive, iCloud) leżą w `~/Library/CloudStorage`
        // i `~/Library/Mobile Documents`: to zwykłe cele użytkownika
        let cloud = [home + "/Library/CloudStorage", home + "/Library/Mobile Documents"]
        if cloud.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
        if path == home + "/Library" || path.hasPrefix(home + "/Library/") { return true }
        if path == home || path.hasPrefix(home + "/") {
            let relative = path.dropFirst(home.count).split(separator: "/")
            if relative.contains(where: { $0.hasPrefix(".") }) { return true }
        }
        return path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." }
    }

    /// Rodzaje Hazela (`hazelkind:`) i identyfikatory UTI zapisane wprost.
    private static let kinds: [String: String] = [
        "Disk Image": "public.disk-image", "ZIP archive": "public.zip-archive", "Image": "public.image", "Movie": "public.movie",
        "Audio": "public.audio", "Folder": "public.folder", "Archive": "public.archive", "PDF": "com.adobe.pdf",
        "Alias": "com.apple.alias-file", "Application": "com.apple.application",
    ]

    static func uti(forKind text: String) -> String? {
        let prefix = "hazelkind:"
        if text.hasPrefix(prefix) { return kinds[String(text.dropFirst(prefix.count))] }
        return text.contains(".") ? text : nil
    }

    private static let units: [String: RelativeUnit] = [
        "Minute": .minute, "Hour": .hour, "Day": .day, "Week": .week, "Month": .month, "Year": .year,
    ]

    /// `NoodleMeasurement`: ilość (`NSDecimalNumber`) i jednostka czasu.
    static func duration(_ measurement: ArchiveValue) -> RelativeDuration? {
        guard measurement.className == "NoodleMeasurement", let amount = integer(measurement["amount"]),
              RelativeDuration.amountLimits.contains(amount),
              let unit = measurement["unit"]?["name"]?.stringValue.flatMap({ units[$0] }) else { return nil }
        return RelativeDuration(amount: amount, unit: unit)
    }

    /// `NSDecimalNumber` jako liczba całkowita: słowa 16-bitowe (little endian) razy 10^wykładnik; ułamki i liczby ujemne odpadają.
    static func integer(_ number: ArchiveValue?) -> Int? {
        // Archiwa Hazela zapisują liczbę jako `NSDecimalNumberPlaceholder` (sprawdzone na prawdziwych plikach), starsze jako `NSDecimalNumber`.
        guard let number, ["NSDecimalNumber", "NSDecimalNumberPlaceholder"].contains(number.className ?? ""),
              case .data(let data)? = number["NS.mantissa"],
              let exponent = number["NS.exponent"]?.intValue, let length = number["NS.length"]?.intValue,
              length >= 0, (-19...19).contains(exponent),                       // złośliwe wartości nie mogą wywrócić arytmetyki
              number["NS.negative"]?.boolValue != true else { return nil }
        let bytes = Array(data)
        var mantissa: UInt64 = 0
        for index in 0..<min(Int(length), bytes.count / 2, 4) {
            mantissa |= (UInt64(bytes[2 * index]) | UInt64(bytes[2 * index + 1]) << 8) << UInt64(16 * index)
        }
        var value = mantissa
        if exponent >= 0 {
            for _ in 0..<min(exponent, 19) { value = value &* 10 }
        } else {
            for _ in 0..<min(-exponent, 19) {
                guard value % 10 == 0 else { return nil }
                value /= 10
            }
        }
        return Int(exactly: value)
    }

    // MARK: - Akcje

    private func actionList(_ rule: ArchiveValue, _ draft: inout Draft) -> ([FileAction], Bool) {
        var actions: [FileAction] = []
        var continues = false
        let list = rule["actions"]?.arrayValue ?? []
        for (index, item) in list.enumerated() {
            if item.className == "HazelContinueAction" {
                continues = true
                if index != list.count - 1 { draft.info(L("„kontynuuj” nie jest ostatnią akcją: kolejne akcje wykonają się przed przekazaniem pliku dalej")) }
                continue
            }
            actions += action(item, &draft)
        }
        return (actions, continues)
    }

    private func action(_ item: ArchiveValue, _ draft: inout Draft) -> [FileAction] {
        let parameter = item["parameter"]
        switch item.className {
        case "HazelMoveAction": return move(item, parameter, copy: false, &draft)
        case "HazelCopyAction": return move(item, parameter, copy: true, &draft)
        case "HazelLabelAction":
            guard let number = parameter?.intValue, (0...7).contains(number) else { return blocked(L("etykieta o nieznanym numerze"), &draft) }
            return [.setColorLabel(ColorLabel(Int(number)))]
        case "HazelAddTagsAction": return tags(parameter, add: true, &draft)
        case "HazelRemoveTagsAction": return tags(parameter, add: false, &draft)
        case "HazelRenameAction": return rename(parameter, &draft)
        case "HazelUnarchiveAction": return [.unarchive(destination: nil)]
        case "HazelOpenAction": return open(item, parameter, &draft)
        case "HazelShortcutAction":
            guard let name = parameter?["name"]?.stringValue, !name.isEmpty else { return blocked(L("Skrót bez nazwy"), &draft) }
            return [.runShortcut(name: name)]
        case "HazelShellScriptAction": return shellScript(parameter, &draft)
        case "HazelAppleScriptAction": return appleScript(parameter, &draft)
        case "HazelPhotosAction":
            let name = parameter?["name"]?.stringValue?.trimmingCharacters(in: .whitespaces)
            if parameter?.className != "NoodleMediaContainerSpecifier" { return blocked(L("import do Zdjęć w nieznanej postaci"), &draft) }
            draft.info(L("import do Zdjęć: oryginał zostaje na miejscu (Hazel go usuwa, jeśli tak ustawiono; dodaj akcję Kosza, jeśli ma zniknąć)"))
            return [.importToPhotos(album: name?.isEmpty == false ? name : nil)]
        case "HazelCreateFolderAction": return subfolder(parameter, &draft)
        default: return blocked(L("nieznana akcja „\(item.className ?? "?")”"), &draft)
        }
    }

    private func blocked(_ message: String, _ draft: inout Draft) -> [FileAction] {
        draft.block(message)
        return []
    }

    private func move(_ item: ArchiveValue, _ parameter: ArchiveValue?, copy: Bool, _ draft: inout Draft) -> [FileAction] {
        let options = item["options"]
        let placement = PlacementOptions(throwAwayDuplicate: options?["throwAwayDupes"]?.isTrue == true)
        // „Zastąp istniejący” w autoMate odkłada stary plik do Kosza (odzyskiwalnie), a nie nadpisuje w miejscu.
        let conflict: ConflictPolicy = options?["replaceExisting"]?.isTrue == true ? .replace : .number
        if !copy, parameter?.className == "HazelTrashFolder" { return [.trash] }
        guard parameter?.className == "HazelConcreteFolder", let path = parameter?["path"]?.stringValue, !path.isEmpty else {
            return blocked(L("\(copy ? "kopiuj" : "przenieś"): cel nie jest folderem (np. wynik poprzedniej akcji)"), &draft)
        }
        let pattern = FilePattern(path)
        if let problem = pattern.destinationProblem { return blocked(L("\(copy ? "kopiuj" : "przenieś") „\(path)”: \(problem)"), &draft) }
        if Self.isProtectedDestination(path) {
            return blocked(L("\(copy ? "kopiuj" : "przenieś") „\(path)”: cel w chronionym miejscu systemu (Library, katalogi z kropką, /etc, /usr…); ustaw go ręcznie, jeśli to zamierzone"), &draft)
        }
        return [copy ? .copy(destination: pattern, conflict: conflict, options: placement) : .move(destination: pattern, conflict: conflict, options: placement)]
    }

    private func tags(_ parameter: ArchiveValue?, add: Bool, _ draft: inout Draft) -> [FileAction] {
        let names = parameter?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? []
        guard !names.isEmpty else { return blocked(L("\(add ? "dodaj" : "usuń") tagi: brak nazw"), &draft) }
        return [add ? .addTags(names) : .removeTags(names)]
    }

    /// „Utwórz folder” z tokenami to w praktyce sortowanie do podfolderu o takiej nazwie (obok pliku).
    private func subfolder(_ parameter: ArchiveValue?, _ draft: inout Draft) -> [FileAction] {
        guard let text = tokenText(parameter, what: "podfolder", &draft) else { return [] }
        let pattern = FilePattern(text)
        let action = FileAction.sortIntoSubfolder(pattern)
        if let problem = action.problem { return blocked(L("podfolder „\(text)”: \(problem)"), &draft) }
        return [action]
    }

    private func rename(_ parameter: ArchiveValue?, _ draft: inout Draft) -> [FileAction] {
        guard let text = tokenText(parameter, what: L("zmiana nazwy"), &draft) else { return [] }
        let pattern = FilePattern(text)
        guard !text.isEmpty, pattern.nameProblem == nil else { return blocked(L("zmiana nazwy: wzorzec „\(text)” jest niepoprawny"), &draft) }
        return [.rename(pattern: pattern, conflict: .number)]
    }

    /// Tokeny Hazela (`HazelFilenameFormatToken`, `HazelCounterFormatToken`) i teksty na wzorzec; `nil` (z blokadą), gdy coś jest nieobsługiwane.
    private func tokenText(_ parameter: ArchiveValue?, what: String, _ draft: inout Draft) -> String? {
        var text = ""
        for token in parameter?.arrayValue ?? [] {
            if let literal = token.stringValue {
                guard !literal.contains("{"), !literal.contains("}") else { draft.block(L("\(what): tekst z nawiasami klamrowymi")); return nil }
                text += literal
                continue
            }
            switch (token.className, token["name"]?.stringValue) {
            case ("HazelFilenameFormatToken", "name"?): text += "{name}"
            case ("HazelFilenameFormatToken", "extension"?): text += "{extension}"
            case ("HazelCounterFormatToken", _): text += "{counter}"
            case ("HazelFilenameFormatToken", "dateAdded"?):
                text += "{added.year}-{added.month}-{added.day}"
                draft.info(L("\(what): data dodania zapisana jako rrrr-mm-dd (format z Hazela nie został odczytany): sprawdź wzorzec"))
            default:
                draft.block(L("\(what): nieobsługiwany element „\(token["name"]?.stringValue ?? token.className ?? "?")”")); return nil
            }
        }
        return text
    }

    /// Skrypt powłoki: wpisany w regule (`HazelShellScript`: powłoka i bajty tekstu) albo plik (`NoodleFileAlias`). Hazel podaje plik jako `$1`.
    private func shellScript(_ parameter: ArchiveValue?, _ draft: inout Draft) -> [FileAction] {
        if parameter?.className == "NoodleFileAlias", let path = parameter?["path"]?.stringValue, !path.isEmpty {
            return [.runScript(ScriptAction(language: .shell, body: .file(path)))]
        }
        guard parameter?.className == "HazelShellScript", case .data(let bytes)? = parameter?["script"],
              let text = String(data: bytes, encoding: .utf8) else { return blocked(L("skrypt powłoki w nieznanej postaci"), &draft) }
        let shell = parameter?["shell"]?.stringValue ?? ScriptAction.defaultShell
        let script = ScriptAction(language: .shell, shell: shell, body: .inline(text))
        if let problem = script.problem { return blocked(L("skrypt powłoki: \(problem)"), &draft) }
        return [.runScript(script)]
    }

    /// AppleScript: skompilowane bajty odzyskujemy do tekstu. Skrypt napisany pod Hazela (`on hazelProcessFile`) nie zadziała pod
    /// `osascript` bez adaptacji do `on run argv`, więc zostaje w regule jako tekst, ale reguła jest zablokowana.
    private func appleScript(_ parameter: ArchiveValue?, _ draft: inout Draft) -> [FileAction] {
        guard parameter?.className == "HazelOSAScript" else { return blocked(L("AppleScript w nieznanej postaci"), &draft) }
        if let path = parameter?["alias"]?["path"]?.stringValue, !path.isEmpty {
            let language: ScriptLanguage = path.hasSuffix(".js") || path.hasSuffix(".jxa") ? .javaScript : .appleScript
            return [.runScript(ScriptAction(language: language, body: .file(path)))]
        }
        guard case .data(let compiled)? = parameter?["data"], let source = decompile(compiled) else {
            return blocked(L("AppleScript: nie udało się odczytać skompilowanego skryptu (zapisz go jako plik tekstowy)"), &draft)
        }
        if source.contains("hazelProcessFile") {
            draft.block(L("AppleScript napisany pod Hazela (obsługa hazelProcessFile): zaadaptuj go do `on run argv` (plik jest pierwszym argumentem); tekst skryptu zachowano w regule"))
        }
        return [.runScript(ScriptAction(language: .appleScript, body: .inline(source)))]
    }

    private func open(_ item: ArchiveValue?, _ parameter: ArchiveValue?, _ draft: inout Draft) -> [FileAction] {
        // „Bring to front” z opcji akcji (domyślnie wyłączone w Hazelu).
        let front = item?["options"]?["bringToFront"]?.isTrue == true
        if parameter?.className == "HazelDefaultAppData" { return [.open(.defaultApp, bringToFront: front)] }
        guard parameter?.className == "HazelAppData", let path = parameter?["alias"]?["path"]?.stringValue,
              let bundleID = appBundleID(path) else {
            return blocked(L("otwórz w aplikacji, której nie znaleziono na tym Macu"), &draft)
        }
        return [.open(.bundleIdentifier(bundleID), bringToFront: front)]
    }
}

private extension ArchiveValue {
    /// Hazel zapisuje flagi raz jako bool, raz jako 0/1.
    var isTrue: Bool? { boolValue ?? intValue.map { $0 != 0 } }
}

public enum HazelRules {
    /// Pliki reguł Hazela mają kilka kilobajtów; większy plik to nie eksport (albo atak na pamięć).
    public static let maxFileBytes = 10 * 1_048_576

    /// Eksport `.hazelrules`: archiwum `NSKeyedArchiver`, w nowszych wersjach poprzedzone nagłówkiem `HZLR` (wersja i skrót, 40 bajtów).
    public static func parse(_ data: Data, translator: HazelTranslator = HazelTranslator()) throws -> HazelImportResult {
        guard data.count <= maxFileBytes else { throw KeyedArchiveError.tooLarge }
        return try translator.translate(KeyedArchive.decode(payload(of: data)))
    }

    static func payload(of data: Data) -> Data {
        guard data.starts(with: Data("HZLR".utf8)), let start = data.range(of: Data("bplist00".utf8))?.lowerBound else { return data }
        return data.subdata(in: start..<data.endIndex)
    }
}

/// Ustawienia lokalne Hazela z `<id>.hazellocalrulesdb` (obok `<id>.hazelrules`): które reguły są włączone, opcje folderu i nazwa pliku reguł.
public struct HazelLocalSettings: Equatable, Sendable {
    /// Identyfikator reguły Hazela → włączona.
    public var active: [String: Bool]
    /// Opcje folderu, których autoMate nie ma na poziomie folderu (np. „odrzucaj duplikaty”, „usuwaj niepełne pobrania”).
    public var purgeDuplicates: Bool?
    public var purgePartialDownloads: Bool?
    /// Nazwa pliku reguł w Hazelu bez rozszerzenia (np. „Downloads”): wskazówka, jaki to folder, gdy nie da się go odnaleźć po numerze.
    public var rulesFileName: String?

    public static func parse(_ data: Data) throws -> HazelLocalSettings {
        guard data.count <= HazelRules.maxFileBytes else { throw KeyedArchiveError.tooLarge }
        return parse(archive: try KeyedArchive.decode(HazelRules.payload(of: data)))
    }

    static func parse(archive root: ArchiveValue) -> HazelLocalSettings {
        var active: [String: Bool] = [:]
        if case .dictionary(let rules)? = root["rules"] {
            for (id, entry) in rules { if let flag = entry["active"]?.isTrue { active[id] = flag } }
        }
        let path = root["rulesFile"]?["path"]?.stringValue
        return HazelLocalSettings(
            active: active, purgeDuplicates: root["options"]?["PurgeDupes"]?.isTrue, purgePartialDownloads: root["options"]?["PurgePartialDownloads"]?.isTrue,
            rulesFileName: path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension })
    }

    /// Plik ustawień obok pliku reguł (ta sama nazwa, rozszerzenie `.hazellocalrulesdb`); `nil`, gdy go nie ma.
    public static func companion(of rulesFile: URL) -> URL? {
        let url = rulesFile.deletingPathExtension().appendingPathExtension("hazellocalrulesdb")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
