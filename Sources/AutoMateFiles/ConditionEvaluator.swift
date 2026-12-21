import Foundation

/// Stan, który silnik dokłada do zdjęcia pliku przy ocenie reguły.
public struct EvaluationContext: Sendable {
    public var now: Date
    /// Kiedy ten plik ostatnio pasował do tej reguły (stan silnika per plik i reguła); `nil` = jeszcze nie pasował.
    public var dateLastMatched: Date?
    /// Kalendarz do pory dnia (`currentTime`).
    public var calendar: Calendar
    /// Odczyt atrybutu Spotlight (`other`); `nil` = nie można odczytać (warunek „nieznany”).
    public var metadata: (any MetadataReading)?
    /// Wykonawca skryptów-warunków; `nil` w podglądzie i teście reguły (warunek „nieznany”: cudzy kod nie jest uruchamiany przy oglądaniu).
    public var scripts: (any ConditionScriptRunning)?
    /// Nazwa reguły (środowisko skryptu-warunku).
    public var ruleName: String

    public init(
        now: Date = Date(), dateLastMatched: Date? = nil, calendar: Calendar = .current, metadata: (any MetadataReading)? = nil,
        scripts: (any ConditionScriptRunning)? = nil, ruleName: String = ""
    ) {
        self.now = now
        self.dateLastMatched = dateLastMatched
        self.calendar = calendar
        self.metadata = metadata
        self.scripts = scripts
        self.ruleName = ruleName
    }
}

/// Ocena warunków na zdjęciu pliku.
///
/// **Trzy wartości.** Gdy atrybutu nie da się ustalić (plik bez daty dodania, folder bez rozmiaru), warunek jest „nieznany” i
/// **nie pasuje wcale, także zanegowany**: w przeciwnym razie reguła „nie w ciągu ostatnich 7 dni → Kosz” kasowałaby pliki o
/// nieznanej dacie. Nieznane propaguje się przez grupy (`all` z nieznanym i bez fałszu jest nieznane, `none` z nieznanym
/// i bez prawdy też), a wynik końcowy „nieznany” to brak dopasowania.
///
/// Reguły porównań: teksty bez rozróżniania wielkości liter i po normalizacji Unicode (macOS zapisuje nazwy rozłożone, a
/// użytkownik wpisuje złożone), regex szuka dopasowania w dowolnym miejscu i też ignoruje wielkość liter (`(?-i)` to zmienia),
/// `name` w operatorze `equals` przyjmuje też pełną nazwę z rozszerzeniem, rozszerzenie można wpisać z kropką, daty względne
/// liczone są kalendarzowo.
public final class ConditionEvaluator: @unchecked Sendable {
    let calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    public func matches(_ node: ConditionNode, for snapshot: FileSnapshot, context: EvaluationContext) -> Bool {
        evaluate(node, snapshot, context) == .yes
    }

    /// Wynik trójwartościowy: pasuje, nie pasuje albo „nieznane” (np. brak treści, model niedostępny): do dziennika sprawdzeń.
    public func verdict(of node: ConditionNode, for snapshot: FileSnapshot, context: EvaluationContext) -> RuleCheckOutcome {
        switch evaluate(node, snapshot, context) {
        case .yes: .matched
        case .no: .notMatched
        case .unknown: .unknown
        }
    }

    public func matches(_ condition: Condition, for snapshot: FileSnapshot, context: EvaluationContext) -> Bool {
        evaluate(.leaf(condition), snapshot, context) == .yes
    }

    // MARK: - Drzewo

    enum Outcome: Equatable { case yes, no, unknown }

    func evaluate(_ node: ConditionNode, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Outcome {
        switch node {
        case .leaf(let condition):
            return leaf(condition, snapshot, context)
        case .group(let mode, let children):
            let results = children.map { evaluate($0, snapshot, context) }
            switch mode {
            case .all:
                if results.contains(.no) { return .no }
                return results.contains(.unknown) ? .unknown : .yes
            case .any:
                if results.contains(.yes) { return .yes }
                return results.contains(.unknown) ? .unknown : .no
            case .none:
                if results.contains(.yes) { return .no }
                return results.contains(.unknown) ? .unknown : .yes
            }
        }
    }

    func leaf(_ condition: Condition, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Outcome {
        guard let base = base(condition, snapshot, context) else { return .unknown }
        return base != condition.negated ? .yes : .no
    }

    /// Wynik bez negacji; `nil` = nieznany albo nieobsługiwane połączenie atrybutu, operatora i wartości.
    func base(_ condition: Condition, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Bool? {
        let attribute = condition.attribute
        switch attribute {
        case .contents:
            // nieznana treść = nieznany wynik: plik, którego nie dało się odczytać, nie pasuje do żadnego warunku na treść (także zanegowanego)
            guard snapshot.contents != nil else { return nil }
            return text(condition, snapshot)
        case .name, .fileName, .fileExtension, .comment, .sourceURL:
            return text(condition, snapshot)
        case .kind:
            return kind(condition, snapshot)
        case .size:
            guard let size = snapshot.size, case .number(let target) = condition.value else { return nil }
            switch condition.op {
            case .equals: return size == target
            case .greaterThan: return size > target
            case .lessThan: return size < target
            default: return nil
            }
        case .tags:
            switch condition.op {
            case .isEmpty: return snapshot.tags.isEmpty
            case .contains:
                guard case .text(let wanted) = condition.value else { return nil }
                let folded = Self.fold(wanted)
                return snapshot.tags.contains { Self.fold($0) == folded }
            default: return nil
            }
        case .colorLabel:
            guard condition.op == .equals, case .number(let label) = condition.value else { return nil }
            return Int64(snapshot.colorLabel) == label
        case .isLocked:
            return condition.op == .isTrue && condition.value == .none ? snapshot.isLocked : nil
        case .dateTaken: return date(condition, snapshot.dateTaken, context)
        case .gpsPlace:
            guard snapshot.placeAttempted else { return nil }
            let p = snapshot.place ?? PlaceName()
            return Self.matchText([p.city, p.area, p.country].filter { !$0.isEmpty }, condition)
        case .gpsLocation:
            let isImage = snapshot.contentTypes.contains("public.image")
            switch condition.op {
            case .isEmpty: return condition.value == .none && isImage ? snapshot.gps == nil : nil               // „bez lokalizacji” dotyczy zdjęć
            case .withinRadius:
                // zdjęcie bez GPS = nieznane (nigdy „poza promieniem”: negacja nie przeniesie zdjęć bez lokalizacji)
                guard let gps = snapshot.gps, case .location(let lat, let lon, let radius) = condition.value else { return nil }
                return gps.distance(to: GPSCoordinate(latitude: lat, longitude: lon)) <= radius
            default: return nil
            }
        case .contentField:
            // nie zapytano modelu (brak treści, model niedostępny) = nieznane, nigdy „nie znaleziono”
            guard condition.op == .containsField, let key = condition.key, snapshot.fieldsAttempted.contains(key) else { return nil }
            return snapshot.fields[key]?.isEmpty == false
        case .customField:
            guard let key = condition.key, snapshot.fieldsAttempted.contains(key) else { return nil }
            if condition.op == .isEmpty { return condition.value == .none ? (snapshot.fields[key] ?? "").isEmpty : nil }
            return Self.matchText([snapshot.fields[key] ?? ""], condition)
        case .anyFile:
            return condition.op == .isTrue && condition.value == .none ? true : nil
        case .currentTime:
            guard case .number(let target) = condition.value else { return nil }
            let parts = context.calendar.dateComponents([.hour, .minute], from: context.now)
            let minutes = Int64((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            switch condition.op {
            case .isAfter: return minutes > target
            case .isBefore: return minutes < target
            default: return nil
            }
        case .subfolderDepth: return count(condition, snapshot.subfolderDepth.map(Int64.init))
        case .subItemCount: return count(condition, snapshot.itemCount.map(Int64.init))
        case .passesShell: return script(condition, .shell, snapshot, context)
        case .passesAppleScript: return script(condition, .appleScript, snapshot, context)
        case .passesJavaScript: return script(condition, .javaScript, snapshot, context)
        case .other: return other(condition, snapshot, context)
        case .dateAdded: return date(condition, snapshot.dateAdded, context)
        case .dateCreated: return date(condition, snapshot.dateCreated, context)
        case .dateModified: return date(condition, snapshot.dateModified, context)
        case .dateLastOpened: return date(condition, snapshot.dateLastOpened, context)
        case .dateLastMatched: return date(condition, context.dateLastMatched, context)
        }
    }

    // MARK: - Liczby, skrypty, Spotlight

    private func count(_ condition: Condition, _ value: Int64?) -> Bool? {
        guard let value, case .number(let target) = condition.value else { return nil }
        switch condition.op {
        case .equals: return value == target
        case .greaterThan: return value > target
        case .lessThan: return value < target
        default: return nil
        }
    }

    private func script(_ condition: Condition, _ language: ScriptLanguage, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Bool? {
        guard condition.op == .isTrue, case .text(let body) = condition.value, let runner = context.scripts else { return nil }
        return runner.passes(language: language, script: body, path: snapshot.path, rule: context.ruleName)
    }

    private func other(_ condition: Condition, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Bool? {
        guard let key = condition.key, !key.isEmpty, let value = context.metadata?.value(at: snapshot.path, key: key) else { return nil }
        switch condition.op {
        case .isEmpty: return condition.value == .none ? value.isEmpty : nil
        case .greaterThan, .lessThan:
            guard case .number(let target) = condition.value, case .number(let number) = value else { return nil }
            return condition.op == .greaterThan ? number > Double(target) : number < Double(target)
        default: return Self.matchText(value.texts, condition)
        }
    }

    // MARK: - Teksty

    static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    private func candidates(_ condition: Condition, _ snapshot: FileSnapshot) -> [String] {
        switch condition.attribute {
        case .name:
            // `equals` przyjmuje też pełną nazwę („raport.pdf”), bo użytkownicy wpisują ją w polu „Nazwa” (przypadek z Forela).
            return condition.op == .equals ? [snapshot.name, snapshot.fileName] : [snapshot.name]
        case .fileName: return [snapshot.fileName]
        case .fileExtension: return [snapshot.fileExtension]
        case .comment: return [snapshot.comment ?? ""]
        case .sourceURL: return snapshot.sourceURLs
        case .contents: return [snapshot.contents ?? ""]
        default: return []
        }
    }

    private func text(_ condition: Condition, _ snapshot: FileSnapshot) -> Bool? {
        let values = candidates(condition, snapshot)
        if condition.op == .isEmpty {
            // Tylko dla atrybutów, które go deklarują w schemacie (komentarz, adres pobrania).
            guard condition.value == .none, condition.attribute == .comment || condition.attribute == .sourceURL else { return nil }
            return values.allSatisfy { $0.isEmpty }
        }
        return Self.matchText(values, condition)
    }

    /// Dopasowanie tekstowe (równa się, zawiera, zaczyna się, kończy się, regex) bez rozróżniania wielkości liter; `nil`, gdy wartość lub operator nie pasują.
    static func matchText(_ values: [String], _ condition: Condition) -> Bool? {
        guard case .text(var wanted) = condition.value else { return nil }
        if condition.attribute == .fileExtension, wanted.hasPrefix(".") { wanted.removeFirst() }
        switch condition.op {
        case .equals: let w = Self.fold(wanted); return values.contains { Self.fold($0) == w }
        case .contains: let w = Self.fold(wanted); return values.contains { Self.fold($0).contains(w) }
        case .beginsWith: let w = Self.fold(wanted); return values.contains { Self.fold($0).hasPrefix(w) }
        case .endsWith: let w = Self.fold(wanted); return values.contains { Self.fold($0).hasSuffix(w) }
        case .matchesRegex:
            // Nazwy z dysków APFS, SMB i archiwów bywają rozłożone (NFD: „ó” = „o” + znak łączący), a wzorzec wpisany z klawiatury
            // jest złożony (NFC): bez sprowadzenia obu do NFC „ó” we wzorcu nie trafiało w taką nazwę.
            guard let regex = Self.sharedRegex(wanted.precomposedStringWithCanonicalMapping) else { return nil }
            return values.contains {
                let text = $0.precomposedStringWithCanonicalMapping
                return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
        default: return nil
        }
    }

    private static let sharedCache = RegexCache()

    static func sharedRegex(_ pattern: String) -> NSRegularExpression? { sharedCache.regex(pattern) }

    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: NSRegularExpression] = [:]
        func regex(_ pattern: String) -> NSRegularExpression? {
            lock.lock(); defer { lock.unlock() }
            if let cached = cache[pattern] { return cached }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            if cache.count > 256 { cache.removeAll() }
            cache[pattern] = regex
            return regex
        }
    }

    // MARK: - Rodzaj

    private func kind(_ condition: Condition, _ snapshot: FileSnapshot) -> Bool? {
        guard case .text(let wanted) = condition.value else { return nil }
        switch condition.op {
        case .conformsTo:
            let w = wanted.lowercased()
            return snapshot.contentTypes.contains { $0.lowercased() == w }
        case .equals:
            guard let description = snapshot.kindDescription else { return nil }
            return Self.fold(description) == Self.fold(wanted)
        default: return nil
        }
    }

    // MARK: - Daty

    /// `value == nil` oznacza „nieznana data”: wszystko poza `isEmpty` (tylko dla daty ostatniego dopasowania) jest wtedy nieznane.
    private func date(_ condition: Condition, _ value: Date?, _ context: EvaluationContext) -> Bool? {
        if condition.op == .isEmpty {
            return condition.attribute == .dateLastMatched && condition.value == .none ? value == nil : nil
        }
        if condition.op == .isAfterLastMatched {
            // „Nowy od ostatniego dopasowania”: plik, który jeszcze nie pasował, jest nowy z definicji.
            guard condition.attribute != .dateLastMatched, condition.value == .none, let value else { return nil }
            guard let matched = context.dateLastMatched else { return true }
            return value > matched
        }
        guard let value else { return nil }
        switch (condition.op, condition.value) {
        case (.inLast, .duration(let duration)):
            guard duration.problem == nil, let from = lowerBound(duration, from: context.now) else { return nil }
            // Data z przyszłości (rozjazd zegarów) też liczy się jako „w ciągu ostatnich”: zanegowane „nie w ciągu” jej nie pominie.
            return value >= from
        case (.isToday, .none):
            return calendar.isDate(value, inSameDayAs: context.now)
        case (.isBefore, .date(let date)): return value < date
        case (.isAfter, .date(let date)): return value > date
        default: return nil
        }
    }

    /// Granica „w ciągu ostatnich”: `teraz − okres` liczone kalendarzowo.
    func lowerBound(_ duration: RelativeDuration, from now: Date) -> Date? {
        calendar.date(byAdding: duration.unit.calendarComponent, value: -duration.amount, to: now)
    }
}
