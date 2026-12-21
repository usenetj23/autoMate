import AutoMateCore
import Foundation

/// Reguła, która pasowała do pliku, i to, co z jej akcjami zrobiono.
public struct MatchedRule: Equatable, Sendable {
    public var ruleID: UUID
    public var ruleName: String
    public var outcomes: [ActionOutcome]

    public init(ruleID: UUID, ruleName: String, outcomes: [ActionOutcome]) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.outcomes = outcomes
    }
}

/// Wynik przepuszczenia jednego pliku przez reguły folderu.
public struct RuleRunResult: Equatable, Sendable {
    public var originalPath: String
    /// Gdzie plik leży po wszystkim; `nil`, gdy go nie ma (Kosz, zniknął).
    public var finalPath: String?
    public var matched: [MatchedRule]
    /// Któraś akcja się nie udała: reszta reguł dla tego pliku nie została wykonana.
    public var failed: Bool
    /// Najbliższa chwila, w której sam upływ czasu zmieni wynik któregoś warunku dla tego pliku (`nil`: nic od czasu nie zależy).
    public var agingDeadline: Date?
    /// Wyniki dla zawartości folderu, gdy reguła miała akcję „uruchom reguły na zawartości folderu”.
    public var contents: [RuleRunResult] = []

    /// Ten wynik i wyniki zawartości folderów (rekurencyjnie), w kolejności.
    public var flattened: [RuleRunResult] { [self] + contents.flatMap(\.flattened) }

    public init(originalPath: String, finalPath: String?, matched: [MatchedRule], failed: Bool, agingDeadline: Date?) {
        self.originalPath = originalPath
        self.finalPath = finalPath
        self.matched = matched
        self.failed = failed
        self.agingDeadline = agingDeadline
    }
}

/// Przepuszcza jeden, już spokojny plik przez reguły folderu od góry: pierwsza pasująca wykonuje akcje i kończy, chyba że ma
/// „kontynuuj”, a wtedy następna reguła widzi plik pod nową ścieżką i z nowymi atrybutami. Jedna funkcja `plan()` dla podglądu
/// i wykonania; tryb podglądu niczego nie zmienia i nie „zużywa” daty ostatniego dopasowania.
///
/// Synchroniczny i bez zegarów: kolejki, obserwacja folderów i timery to sprawa `FileRuleEngine`.
public final class FileRuleProcessor: @unchecked Sendable {
    private let attributes: any FileAttributeReading
    private let operations: any FileOperating
    private let executor: FileActionExecutor
    private let history: FileHistoryStore
    private let planner: FilePlanner
    private let evaluator = ConditionEvaluator()
    private let now: @Sendable () -> Date
    private let contents: any ContentExtracting
    private let metadata: any MetadataReading
    private let fieldExtractor: any FieldExtracting
    private let placeNamer: any PlaceNaming
    private let conditionScripts: any ConditionScriptRunning

    public init(
        attributes: any FileAttributeReading = SystemFileAttributes(), operations: any FileOperating = LiveFileOperations(),
        executor: FileActionExecutor? = nil, history: FileHistoryStore, now: @escaping @Sendable () -> Date = { Date() },
        planner: FilePlanner? = nil, contents: any ContentExtracting = SystemContentExtractor(),
        metadata: any MetadataReading = SystemMetadataReader(), conditionScripts: any ConditionScriptRunning = SystemConditionScriptRunner(),
        fieldExtractor: any FieldExtracting = SystemFieldExtractor(), placeNamer: any PlaceNaming = SystemPlaceNamer.shared
    ) {
        self.placeNamer = placeNamer
        self.fieldExtractor = fieldExtractor
        self.contents = contents
        self.metadata = metadata
        self.conditionScripts = conditionScripts
        self.attributes = attributes
        self.operations = operations
        self.history = history
        self.now = now
        self.executor = executor ?? FileActionExecutor(operations: operations, history: history, now: now)
        self.planner = planner ?? FilePlanner(exists: { [operations] in operations.exists($0) })
    }

    /// Dociąga drogie dane pliku dla reguły: treść (raz na plik w przebiegu, z pamięci podręcznej między przebiegami), pola z treści
    /// i nazwę miejsca.
    private func enrich(
        _ snapshot: inout FileSnapshot, for rule: FileRule, contentsNeeded: Bool, extracted: inout String??,
        fields fieldResults: inout [String: FieldExtraction]
    ) {
        let key = InsightCache.Key(snapshot)
        if contentsNeeded {
            if extracted == nil {
                if let key, let cached = Self.insights.text(key) {
                    extracted = .some(cached)
                } else {
                    let text = contents.text(at: snapshot.path, snapshot: snapshot)
                    // Plik tylko w chmurze: brak treści nie trafia do pamięci, bo pobranie nie zmienia rozmiaru ani daty pliku.
                    // Brak dostępu (np. przed nadaniem Pełnego dostępu do dysku) też nie: po nadaniu treść ma zostać odczytana.
                    if let key, !DatalessFile.isDataless(snapshot.path), FileManager.default.isReadableFile(atPath: snapshot.path) {
                        Self.insights.setText(text, key)
                    }
                    extracted = .some(text)
                }
            }
            snapshot.contents = extracted ?? nil
        }
        if rule.needsPlaceName { lookUpPlace(&snapshot) }
        for leaf in rule.conditions.leaves where leaf.attribute == .contentField {
            guard let name = leaf.key, fieldResults[name] == nil, case .text(let description) = leaf.value, !description.isEmpty,
                  let text = snapshot.contents, !text.isEmpty else { continue }
            if let key, let cached = Self.insights.field(description, key) {
                fieldResults[name] = cached
            } else {
                let outcome = fieldExtractor.extract(description, from: text)
                if let key, !Self.isUnavailable(outcome) { Self.insights.setField(outcome, description, key) }
                fieldResults[name] = outcome
            }
        }
        Self.apply(fieldResults, to: &snapshot)
    }

    /// Pola odczytane już w tym przebiegu (także przez wcześniejsze reguły) są widoczne dla każdej kolejnej reguły.
    private static func apply(_ fieldResults: [String: FieldExtraction], to snapshot: inout FileSnapshot) {
        for (name, outcome) in fieldResults {
            switch outcome {
            case .value(let value): snapshot.fields[name] = value; snapshot.fieldsAttempted.insert(name)
            case .notFound: snapshot.fieldsAttempted.insert(name)
            case .unavailable: break                                                    // model niedostępny: warunek zostaje „nieznany”
            }
        }
    }

    private static func isUnavailable(_ outcome: FieldExtraction) -> Bool {
        if case .unavailable = outcome { return true } else { return false }
    }

    private func lookUpPlace(_ snapshot: inout FileSnapshot) {
        guard let gps = snapshot.gps else { return }
        switch placeNamer.lookup(gps) {
        case .found(let name): snapshot.place = name; snapshot.placeAttempted = true
        case .nothing: snapshot.placeAttempted = true
        case .unavailable: break                                                        // wyłączone albo brak usługi: „nieznane”
        }
    }

    /// Treść i pola z treści przeżywają przebudowę silnika (zapis reguł, wybudzenie): kluczem jest wersja pliku.
    static let insights = InsightCache()

    /// `reserved` zbiera ścieżki docelowe w obrębie jednego przebiegu, żeby dwa pliki nie dostały tej samej nazwy.
    ///
    /// **Reguła działa na pliku raz, dopóki plik się nie zmieni**: gdy reguła już pasowała do tego pliku (`date_last_matched`) i plik
    /// nie był od tego czasu modyfikowany, przebieg automatyczny jej nie powtarza. Bez tego każdy skan (start, wybudzenie, zapis reguł,
    /// podłączenie dysku) kopiowałby plik, uruchamiał skrypt i Skrót albo importował do Zdjęć jeszcze raz. `force` (jawne „Uruchom teraz”)
    /// pomija tę ochronę.
    public func process(
        path: String, in folder: WatchedFolder, dryRun: Bool, reserved: inout Set<String>, batchID: UUID = UUID(), force: Bool = false,
        contentsDepth: Int = 0
    ) -> RuleRunResult {
        var result = RuleRunResult(originalPath: path, finalPath: path, matched: [], failed: false, agingDeadline: nil)
        var current = path
        let moment = now()
        // Treść czytamy tylko wtedy, gdy jakaś reguła o nią pyta, i raz na plik (ten sam tekst służy całemu łańcuchowi reguł).
        func readsContents(_ rule: FileRule) -> Bool { rule.conditions.leaves.contains { $0.attribute == .contents || $0.attribute == .contentField } }
        let needsContents = folder.rules.contains { $0.enabled && !$0.isBlocked && readsContents($0) }
        var extracted: String??
        /// Pola wyodrębnione z treści tego pliku (nazwa → wynik), żeby model pytać raz na pole, a kolejne reguły widziały wynik.
        var fieldResults: [String: FieldExtraction] = [:]
        for rule in folder.rules where rule.enabled && !rule.isBlocked {
            guard var snapshot = try? attributes.read(path: current) else {
                result.finalPath = nil
                return result
            }
            let identity = operations.identity(of: current)
            let lastMatched = identity.flatMap { try? history.dateLastMatched(rule: rule.id, identity: $0) } ?? nil
            snapshot.subfolderDepth = Self.depth(of: current, in: folder)
            Self.apply(fieldResults, to: &snapshot)
            // Najpierw ocena na tanich danych (bez treści, pól, nazwy miejsca i skryptów). Logika jest trójwartościowa, więc wynik
            // rozstrzygnięty bez tych danych nie zmieni się po ich dociągnięciu: OCR, model, geokodowanie i skrypty idą tylko wtedy,
            // gdy bez nich wynik zostaje „nieznany”.
            let cheap = EvaluationContext(now: moment, dateLastMatched: lastMatched, metadata: metadata, scripts: nil, ruleName: rule.name)
            var verdict = evaluator.verdict(of: rule.conditions, for: snapshot, context: cheap)
            let expensive = readsContents(rule) || rule.conditions.leaves.contains {
                [.gpsPlace, .passesShell, .passesAppleScript, .passesJavaScript].contains($0.attribute)
            }
            var enriched = false
            if verdict == .unknown, expensive {
                enriched = true
                enrich(&snapshot, for: rule, contentsNeeded: needsContents && readsContents(rule), extracted: &extracted, fields: &fieldResults)
                // Skrypty-warunki działają tylko przy prawdziwym przetwarzaniu: podgląd i test reguły ich nie uruchamiają (warunek „nieznany”).
                let context = EvaluationContext(now: moment, dateLastMatched: lastMatched, metadata: metadata,
                                                scripts: dryRun ? nil : conditionScripts, ruleName: rule.name)
                verdict = evaluator.verdict(of: rule.conditions, for: snapshot, context: context)
            }
            // Dopasowana reguła potrzebuje tych danych też w akcjach ({field.…}, {gps.city}), nawet gdy wynik rozstrzygnął się bez nich.
            if verdict == .matched, !enriched, expensive || rule.needsPlaceName {
                enrich(&snapshot, for: rule, contentsNeeded: needsContents && readsContents(rule), extracted: &extracted, fields: &fieldResults)
            }
            func record(_ outcome: RuleCheckOutcome, note: String? = nil) {
                try? history.recordCheck(RuleCheck(timestamp: moment, folderID: folder.id, ruleID: rule.id, ruleName: rule.name, path: current,
                                                   modified: snapshot.dateModified, outcome: outcome, note: note))
            }
            guard verdict == .matched else {
                record(verdict, note: verdict == .unknown ? L("warunek nie dał się ocenić (brak danych, treści albo model niedostępny)") : nil)
                continue
            }
            if !force, !dryRun, let lastMatched, (snapshot.dateModified ?? .distantPast) <= lastMatched.addingTimeInterval(Self.matchedDatePrecision) {
                record(.alreadyApplied, note: L("już zadziałała na tej wersji pliku"))
                if rule.continueMatching { continue } else { break }          // już zadziałała na tym (niezmienionym) pliku
            }
            record(.matched, note: dryRun ? L("podgląd (nic nie zmieniono)") : nil)

            let plan = planner.plan(rule, for: snapshot, now: moment, reserved: &reserved, watchedRoot: ((folder.path as NSString).expandingTildeInPath as NSString).standardizingPath)
            let outcomes = executor.execute(plan, rule: rule, folderID: folder.id, batchID: batchID, dryRun: dryRun)
            result.matched.append(MatchedRule(ruleID: rule.id, ruleName: rule.name, outcomes: outcomes))
            // Czas po akcjach, nie sprzed nich: akcja zmieniająca plik w miejscu (skrypt, Skrót, Automator) zostawia datę modyfikacji
            // późniejszą niż początek przebiegu, a wtedy kolejny skan uznałby własny wynik reguły za nową wersję pliku (pętla).
            // Plik z datą modyfikacji w przyszłości (zły zegar aparatu, archiwum z innej strefy) byłby inaczej zawsze „nowszy” niż
            // dopasowanie: zmiana nazwy dopisywałaby przedrostek w nieskończoność. Edycja takiego pliku przed tą datą nie uruchomi
            // reguły ponownie (rzadki przypadek, świadomie).
            let matchedAt = max(moment, now(), snapshot.dateModified ?? .distantPast)
            let place = dryRun ? nil : location(after: outcomes, from: current)
            // Plik w Koszu nie dostaje pamięci „już zadziałała”: jego numer może wrócić do obiegu (FAT/exFAT) z nowym plikiem.
            if let identity, let place, case .at = place { try? history.setMatched(rule: rule.id, identity: identity, at: matchedAt) }

            if outcomes.contains(where: { $0.status == .failed }) {
                result.failed = true
                break
            }
            if outcomes.contains(where: { if case .system(.ignore) = $0.planned.action, $0.status != nil { true } else { false } }) { break }
            // Najpierw położenie po akcjach, potem zawartość: folder przeniesiony tą samą regułą jest przeglądany tam, gdzie trafił.
            var gone = false
            if let place {
                switch place {
                case .gone:
                    gone = true
                case .at(let moved):
                    current = moved
                    // Narzędzie zapisujące przez plik tymczasowy i zamianę daje nowy i-węzeł: wynik reguły też jest „już obsłużony”.
                    if let after = operations.identity(of: moved), after != identity {
                        try? history.setMatched(rule: rule.id, identity: after, at: matchedAt)
                    }
                }
            } else {
                gone = Self.plansRemoval(outcomes)                                      // podgląd: folder do Kosza nie ma już zawartości
            }
            if !gone, contentsDepth < Self.maxContentsDepth, outcomes.contains(where: { if case .system(.runRulesOnContents) = $0.planned.action, $0.planned.status == .willRun { true } else { false } }) {
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: current)) ?? []).sorted().filter { SystemFileFilter.classify(name: $0) != .ignore }
                for name in names {
                    result.contents.append(process(path: current + "/" + name, in: folder, dryRun: dryRun, reserved: &reserved, batchID: batchID, force: force, contentsDepth: contentsDepth + 1))
                }
            }
            if gone, !dryRun {
                result.finalPath = nil
                return result
            }
            if !rule.continueMatching { break }
        }
        result.finalPath = result.failed || !dryRun ? (operations.exists(current) ? current : nil) : path
        if let final = result.finalPath, let snapshot = try? attributes.read(path: final) {
            result.agingDeadline = agingDeadline(for: snapshot, rules: folder.rules, now: moment)
        }
        return result
    }

    /// Dziennik zapisuje datę dopasowania tekstem ISO z milisekundami, a odczyt bywa o 1–2 ms wcześniejszy niż zapis (obcięcie i
    /// zaokrąglenia liczby zmiennoprzecinkowej), podczas gdy data modyfikacji pliku ma nanosekundy. Bez tolerancji plik zmieniony przez
    /// akcję tuż przed zapisem dopasowania wyglądałby na nowszą wersję (pętla). 10 ms to mniej, niż trwa jakakolwiek ręczna zmiana.
    static let matchedDatePrecision: TimeInterval = 0.01

    private static func plansRemoval(_ outcomes: [ActionOutcome]) -> Bool {
        outcomes.contains { outcome in
            guard outcome.planned.status == .willRun else { return false }
            switch outcome.planned.action {
            case .trash, .deleteFromTrash: return true
            default: return false
            }
        }
    }

    /// Najgłębszy poziom zawartości przetwarzany akcją „uruchom reguły na zawartości folderu” (ochrona przed pętlą).
    static let maxContentsDepth = 3

    /// Głębokość pliku względem folderu (0 = bezpośrednio w nim); `nil`, gdy plik leży poza folderem.
    static func depth(of path: String, in folder: WatchedFolder) -> Int? {
        let root = ((folder.path as NSString).expandingTildeInPath as NSString).standardizingPath
        let parent = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        if parent == root { return 0 }
        guard parent.hasPrefix(root + "/") else { return nil }
        return parent.dropFirst(root.count + 1).split(separator: "/").count
    }

    private enum Location { case at(String), gone }

    /// Gdzie jest plik po wykonanych akcjach: przeniesienie i zmiana nazwy zmieniają ścieżkę, Kosz zabiera plik.
    private func location(after outcomes: [ActionOutcome], from start: String) -> Location {
        var current = start
        for outcome in outcomes where outcome.status == .applied {
            if outcome.planned.discardsSource { return .gone }
            switch outcome.planned.action {
            case .move, .rename, .sortIntoSubfolder: current = outcome.resultPath ?? outcome.planned.destination ?? current
            case .trash, .deleteFromTrash: return .gone
            default: break
            }
        }
        return .at(current)
    }

    private func agingDeadline(for snapshot: FileSnapshot, rules: [FileRule], now: Date) -> Date? {
        let identity = operations.identity(of: snapshot.path)
        return rules.filter { $0.enabled && !$0.isBlocked }.compactMap { rule -> Date? in
            let last = identity.flatMap { try? history.dateLastMatched(rule: rule.id, identity: $0) } ?? nil
            return evaluator.nextTransition(of: rule.conditions, for: snapshot, context: EvaluationContext(now: now, dateLastMatched: last))
        }.min()
    }
}
