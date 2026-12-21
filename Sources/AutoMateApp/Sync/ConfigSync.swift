import AutoMateCore
import AutoMateFiles
import AutoMateRules
import AutoMateTriggers
import Foundation

// Synchronizacja i kopia zapasowa konfiguracji między Makami przez dowolny wspólny folder (iCloud Drive, OneDrive, Dropbox, SMB), jak w
// Intermezzo: każdy Mac zapisuje tylko własny plik (`<folder>/autoMate/<deviceID>.json`) i czyta cudze, więc chmura nigdy nie scala jednej
// bazy z dwóch miejsc. RÓŻNICA: kopia jest automatyczna, ale **przejęcie cudzej konfiguracji jest zawsze jawne**, bo pliki zawierają
// AppleScript, skrypty i reguły kasujące; zsynchronizowane skrypty nie mogą wykonać się u Ciebie bez Twojej wiedzy.

public enum SyncFileName: String, CaseIterable, Sendable {
    case config = "config.yaml"
    case triggers = "triggers.yaml"
    case fileRules = "file-rules.yaml"
}

public struct SyncedFile: Codable, Equatable, Sendable {
    public var text: String
    public var changedAt: Date
    public init(text: String, changedAt: Date) { self.text = text; self.changedAt = changedAt }
}

/// Plik, który jeden Mac zapisuje w folderze synchronizacji.
public struct SyncSnapshot: Codable, Equatable, Sendable {
    public static let schema = 1
    public static let maxFileBytes = 2_000_000

    public var schema = SyncSnapshot.schema
    public var deviceID: String
    public var deviceName: String
    public var writtenAt: Date
    public var files: [String: SyncedFile]

    public init(deviceID: String, deviceName: String, writtenAt: Date, files: [String: SyncedFile]) {
        self.deviceID = deviceID; self.deviceName = deviceName; self.writtenAt = writtenAt; self.files = files
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SyncSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(SyncSnapshot.self, from: data)
    }
}

/// Propozycja przejęcia pliku z innego Maca (nigdy nie stosowana sama).
public struct SyncProposal: Equatable, Sendable, Identifiable {
    public var id: String { "\(file.rawValue)@\(deviceID)" }
    public var file: SyncFileName
    public var deviceID: String
    public var deviceName: String
    public var text: String
    public var changedAt: Date
    /// `nil`, gdy lokalnie nie ma pliku (np. nowy Mac).
    public var localChangedAt: Date?
}

public enum ConfigSync {
    /// Najnowszy snapshot każdego Maca (ten sam Mac może mieć pliki w kilku folderach).
    public static func newestPerDevice(_ snapshots: [SyncSnapshot]) -> [SyncSnapshot] {
        var best: [String: SyncSnapshot] = [:]
        for snapshot in snapshots where (best[snapshot.deviceID]?.writtenAt ?? .distantPast) < snapshot.writtenAt || best[snapshot.deviceID] == nil {
            best[snapshot.deviceID] = snapshot
        }
        return best.values.sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    /// Dla każdego pliku najnowsza wersja z innych Maców, o ile różni się treścią od lokalnej i jest od niej nowsza (albo lokalnej brak).
    /// Wersja, która się nie parsuje, nie jest proponowana (`validate`).
    public static func proposals(
        local: [SyncFileName: SyncedFile], peers: [SyncSnapshot], me: String, excludedFolders: Set<UUID> = [],
        validate: (SyncFileName, String) -> Bool = ConfigSync.isValid
    ) -> [SyncProposal] {
        var out: [SyncProposal] = []
        for name in SyncFileName.allCases {
            let candidates = peers.filter { $0.deviceID != me }.compactMap { snapshot -> (SyncSnapshot, SyncedFile)? in
                snapshot.files[name.rawValue].map { (snapshot, $0) }
            }
            guard let (snapshot, file) = candidates.max(by: { $0.1.changedAt < $1.1.changedAt }) else { continue }
            if let mine = local[name], equivalent(name, mine.text, file.text, excluding: excludedFolders) || mine.changedAt >= file.changedAt { continue }
            guard file.text.utf8.count <= SyncSnapshot.maxFileBytes, validate(name, file.text) else { continue }
            out.append(SyncProposal(file: name, deviceID: snapshot.deviceID, deviceName: snapshot.deviceName, text: file.text,
                                    changedAt: file.changedAt, localChangedAt: local[name]?.changedAt))
        }
        return out
    }

    /// Czy dwa teksty znaczą to samo. Reguły plikowe porównujemy bez trybu podglądu (`preview_only`): to ustawienie lokalne każdego Maca
    /// i nie jest przejmowane dla znanych folderów, więc samo nie może uzasadniać propozycji (inaczej oba Maki proponowałyby sobie
    /// nawzajem ten sam plik w kółko).
    static func equivalent(_ name: SyncFileName, _ a: String, _ b: String, excluding excluded: Set<UUID> = []) -> Bool {
        if a == b { return true }
        guard name == .fileRules, let x = try? FileRuleFile.parse(yaml: a), let y = try? FileRuleFile.parse(yaml: b) else { return false }
        return comparable(x, excluding: excluded) == comparable(y, excluding: excluded)
    }

    /// Zestaw do porównania: bez folderów wyłączonych z synchronizacji i bez trybu podglądu.
    private static func comparable(_ set: FileRuleSet, excluding excluded: Set<UUID>) -> FileRuleSet {
        var copy = set
        copy.folders.removeAll { excluded.contains($0.id) }
        for index in copy.folders.indices { copy.folders[index].previewOnly = false }
        return copy
    }

    /// Tekst reguł plikowych bez wskazanych folderów (to wychodzi do chmury). `nil`, gdy pliku nie da się odczytać, a są foldery
    /// do pominięcia: wtedy nie wysyłamy go wcale (inaczej foldery „Tylko ten Mac” wyszłyby do chmury razem z resztą).
    public static func withoutFolders(_ text: String, ids: Set<UUID>) -> String? {
        guard !ids.isEmpty else { return text }
        guard var set = try? FileRuleFile.parse(yaml: text) else { return nil }
        set.folders.removeAll { ids.contains($0.id) }
        return FileRuleFile.encode(set)
    }

    public struct KnownFolder: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var path: String
        /// Folder istnieje w lokalnym pliku (inaczej widać go tylko u innych Maców).
        public var isLocal: Bool
        public var sources: [String]
    }

    /// Foldery reguł plikowych znane temu Macowi i innym (do ekranu wyłączeń). Lokalne pierwsze, każdy folder raz.
    public static func knownFolders(localText: String?, peers: [SyncSnapshot]) -> [KnownFolder] {
        var out: [KnownFolder] = []
        func add(_ folder: WatchedFolder, from source: String, local: Bool) {
            if let index = out.firstIndex(where: { $0.id == folder.id }) {
                if !out[index].sources.contains(source) { out[index].sources.append(source) }
            } else {
                out.append(KnownFolder(id: folder.id, path: folder.path, isLocal: local, sources: [source]))
            }
        }
        if let localText, let set = try? FileRuleFile.parse(yaml: localText) { set.folders.forEach { add($0, from: "ten Mac", local: true) } }
        for peer in peers {
            guard let file = peer.files[SyncFileName.fileRules.rawValue], let set = try? FileRuleFile.parse(yaml: file.text) else { continue }
            set.folders.forEach { add($0, from: peer.deviceName, local: false) }
        }
        return out
    }

    public static func isValid(_ name: SyncFileName, _ text: String) -> Bool {
        switch name {
        case .config: return (try? Configuration.parse(yaml: text)) != nil
        case .triggers: return (try? TriggerFile.parse(yaml: text)) != nil
        case .fileRules: return (try? FileRuleFile.parse(yaml: text)) != nil
        }
    }

    /// Tekst, który faktycznie ląduje na dysku po przejęciu. Dla reguł plikowych: nowe foldery startują w trybie podglądu, a każda reguła
    /// nowa albo zmieniona względem lokalnej, która robi coś poza zwykłym porządkowaniem plików (`needsReview`), wchodzi **wyłączona**.
    /// `config.yaml` i `triggers.yaml` nie mają przełącznika reguły: ich kod pokazuje potwierdzenie (`codeSummary` i pełna treść).
    public static func sanitized(_ name: SyncFileName, incoming: String, local: String?, excludedFolders: Set<UUID> = []) throws -> String {
        guard name == .fileRules else { return incoming }
        var set = try FileRuleFile.parse(yaml: incoming)
        let mine = local.flatMap { try? FileRuleFile.parse(yaml: $0) }
        set.folders.removeAll { excludedFolders.contains($0.id) }                       // wyłączone z synchronizacji: nie przejmujemy
        let localDestinations = Self.destinations(of: mine)
        for folderIndex in set.folders.indices {
            let known = mine?.folders.first { $0.id == set.folders[folderIndex].id }
            // Nowy folder startuje w podglądzie; znany zachowuje lokalny tryb (podgląd to ustawienie tego Maca, nie część wspólnej
            // konfiguracji). Znany folder pod inną ścieżką też idzie do podglądu: obcy plik nie może skierować aktywnych reguł gdzie indziej.
            let moved = known.map { !Self.samePath($0.path, set.folders[folderIndex].path) } ?? false
            set.folders[folderIndex].previewOnly = moved ? true : (known?.previewOnly ?? true)
            let active = !set.folders[folderIndex].previewOnly
            for ruleIndex in set.folders[folderIndex].rules.indices {
                let rule = set.folders[folderIndex].rules[ruleIndex]
                guard known?.rules.first(where: { $0.id == rule.id }) != rule else { continue }
                // W aktywnym folderze nowa albo zmieniona reguła z celem, którego ten Mac jeszcze nie używa, czeka na zatwierdzenie
                // (inaczej obcy plik mógłby od razu kopiować dokumenty do folderu, który czyta ktoś inny).
                let unknownTarget = active && !Self.destinations(of: rule).isSubset(of: localDestinations)
                guard Self.needsReview(rule) || unknownTarget else { continue }
                set.folders[folderIndex].rules[ruleIndex].enabled = false
            }
        }
        // Własne foldery wyłączone z synchronizacji zostają, mimo że w przychodzącym pliku ich nie ma.
        set.folders += (mine?.folders ?? []).filter { excludedFolders.contains($0.id) }
        return FileRuleFile.encode(set)
    }

    /// Co zmieni przejęcie pliku reguł względem lokalnego (do okna potwierdzenia): reguły, które wejdą wyłączone, i foldery, które
    /// przejdą w podgląd. Liczone na tym samym `sanitized`, które zapisze plik.
    public static func reviewSummary(_ name: SyncFileName, incoming: String, local: String?, excludedFolders: Set<UUID> = []) -> [String] {
        guard name == .fileRules, let text = try? sanitized(name, incoming: incoming, local: local, excludedFolders: excludedFolders),
              let result = try? FileRuleFile.parse(yaml: text), let original = try? FileRuleFile.parse(yaml: incoming) else {
            return codeSummary(name, incoming)
        }
        let mine = local.flatMap { try? FileRuleFile.parse(yaml: $0) }
        var lines: [String] = []
        for folder in result.folders {
            let label = (folder.path as NSString).lastPathComponent
            if let known = mine?.folders.first(where: { $0.id == folder.id }), !samePath(known.path, folder.path) {
                lines.append(L("folder „\(known.path)” zmieni ścieżkę na „\(folder.path)”: przejdzie w podgląd"))
            }
            let sent = original.folders.first { $0.id == folder.id }
            for rule in folder.rules where !rule.enabled && sent?.rules.first(where: { $0.id == rule.id })?.enabled == true {
                let targets = destinations(of: rule).sorted()
                lines.append(targets.isEmpty
                    ? L("„\(rule.name)” (\(label)): wejdzie wyłączona")
                    : L("„\(rule.name)” (\(label)): wejdzie wyłączona, cel: \(targets.joined(separator: ", "))"))
            }
        }
        return lines
    }

    /// Miejsca, do których reguły zapisują pliki (przeniesienie, kopia, synchronizacja, alias), jako zapisane wzorce.
    static func destinations(of rule: FileRule) -> Set<String> {
        Set(rule.actions.compactMap { action -> String? in
            switch action {
            case .move(let pattern, _, _), .copy(let pattern, _, _): pattern.raw
            case .system(.syncTo(let pattern)): pattern.raw
            case .system(.makeAlias(let pattern)): pattern?.raw
            default: nil
            }
        })
    }

    private static func destinations(of set: FileRuleSet?) -> Set<String> {
        Set((set?.folders ?? []).flatMap { $0.rules.flatMap { destinations(of: $0) } })
    }

    private static func samePath(_ a: String, _ b: String) -> Bool {
        func normal(_ path: String) -> String { ((path as NSString).expandingTildeInPath as NSString).standardizingPath }
        return normal(a) == normal(b)
    }

    /// Reguła z innego Maca wymaga zatwierdzenia, gdy któraś akcja nie jest obojętna albo warunek uruchamia skrypt.
    static func needsReview(_ rule: FileRule) -> Bool {
        !rule.actions.allSatisfy(isInert) || rule.conditions.leaves.contains { Self.scriptConditions.contains($0.attribute) }
    }

    private static let scriptConditions: Set<FileAttribute> = [.passesShell, .passesAppleScript, .passesJavaScript]

    /// **Lista dozwolonych** (nowe rodzaje akcji są domyślnie „do zatwierdzenia”): tylko lokalne porządkowanie bez kasowania — przeniesienie,
    /// kopia, nazwa, etykiety, tagi, komentarz, archiwum obok pliku, alias, powiadomienie. Kosz, kod (skrypt, Skrót, Automator), otwieranie,
    /// rozpakowanie, import do Zdjęć/Muzyki/TV i wysyłanie na serwer zawsze czekają na zatwierdzenie.
    static func isInert(_ action: FileAction) -> Bool {
        switch action {
        // Cel w chronionym miejscu (LaunchAgents, profile powłoki, ukryte i systemowe foldery) nigdy nie jest obojętny.
        case .move(let pattern, _, _), .copy(let pattern, _, _), .system(.syncTo(let pattern)):
            return !DestinationSafety.isProtected(pattern.raw)
        case .system(.makeAlias(let pattern)):
            return pattern.map { !DestinationSafety.isProtected($0.raw) } ?? true
        case .rename(let pattern, _), .sortIntoSubfolder(let pattern):
            return !DestinationSafety.hasHiddenComponent(pattern.raw)          // np. nazwa „.zshenv” albo podfolder „.config”
        case .setColorLabel, .addTags, .removeTags: return true
        case .system(let system):
            switch system {
            case .addComment, .setExtensionHidden, .setLocked, .archive, .showInFinder, .pause, .notify, .ignore: return true
            default: return false
            }
        default: return false
        }
    }

    /// Co w przejmowanym pliku uruchamia kod albo wysyła dane (do okna potwierdzenia); pusta lista: nic takiego.
    public static func codeSummary(_ name: SyncFileName, _ text: String) -> [String] {
        switch name {
        case .config:
            guard let configuration = try? Configuration.parse(yaml: text) else { return [] }
            return configuration.rules.flatMap { rule in (rule.onEnter + rule.onExit).compactMap { describe($0, in: rule.name) } }
        case .triggers:
            guard let triggers = try? TriggerFile.parse(yaml: text) else { return [] }
            return triggers.flatMap { trigger in
                Set(([trigger.defaultAction] + trigger.eventActions.values.map(Optional.some)).compactMap { $0?.shortcut?.name })
                    .sorted().map { L("„\(trigger.name)”: Skrót „\($0)”") }
            }
        case .fileRules:
            guard let set = try? FileRuleFile.parse(yaml: text) else { return [] }
            return set.folders.flatMap { folder in
                folder.rules.filter(needsReview).map { L("„\($0.name)” (\((folder.path as NSString).lastPathComponent)): wejdzie wyłączona") }
            }
        }
    }

    private static func describe(_ action: ActionSpec, in rule: String) -> String? {
        switch action {
        case .appleScript(let source):
            let firstLine = source.split(separator: "\n").first.map(String.init) ?? ""
            return L("„\(rule)”: AppleScript: \(firstLine.prefix(80))")
        case .shortcut(let name, _): return L("„\(rule)”: Skrót „\(name)”")
        default: return nil
        }
    }
}

/// Dyski: zapis i odczyt snapshotów w folderach synchronizacji.
public enum SyncFolderIO {
    public static func syncDirectory(in folder: URL) -> URL { folder.appendingPathComponent("autoMate", isDirectory: true) }

    /// Zapis własnego pliku (atomowy, 0600). Inne pliki w folderze nigdy nie są ruszane.
    public static func write(_ snapshot: SyncSnapshot, to folder: URL) throws {
        let dir = syncDirectory(in: folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("\(snapshot.deviceID).json")
        let temp = dir.appendingPathComponent(".\(snapshot.deviceID).json.tmp")
        try snapshot.encoded().write(to: temp, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
    }

    /// Snapshoty innych Maców z jednego folderu; uszkodzone i zbyt duże pliki są pomijane.
    public static func readPeers(in folder: URL, excluding me: String) -> [SyncSnapshot] {
        let dir = syncDirectory(in: folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") && $0 != "\(me).json" }.compactMap { name in
            let url = dir.appendingPathComponent(name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= SyncSnapshot.maxFileBytes * 4,
                  let data = try? Data(contentsOf: url), var snapshot = try? SyncSnapshot.decode(data), snapshot.schema == SyncSnapshot.schema
            else { return nil }
            // Plik, który po rozwinięciu aliasów YAML byłby ogromny („bomba aliasów”), nie trafia do żadnego parsera.
            snapshot.files = snapshot.files.filter { YAMLLimits.isWithinLimits($0.value.text) }
            return snapshot
        }
    }

    /// Lokalne pliki konfiguracji (z datą modyfikacji) z katalogu danych.
    public static func localFiles(in directory: URL) -> [SyncFileName: SyncedFile] {
        var out: [SyncFileName: SyncedFile] = [:]
        for name in SyncFileName.allCases {
            let url = directory.appendingPathComponent(name.rawValue)
            guard let text = try? String(contentsOf: url, encoding: .utf8), text.utf8.count <= SyncSnapshot.maxFileBytes,
                  let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
            out[name] = SyncedFile(text: text, changedAt: date)
        }
        return out
    }

    /// Przejmuje plik: waliduje, zapisuje atomowo z prawami 0600 i zostawia poprzednią wersję w `<plik>.bak`.
    public static func apply(_ proposal: SyncProposal, in directory: URL, excludedFolders: Set<UUID> = []) throws {
        let url = directory.appendingPathComponent(proposal.file.rawValue)
        let local = try? String(contentsOf: url, encoding: .utf8)
        let text = try ConfigSync.sanitized(proposal.file, incoming: proposal.text, local: local, excludedFolders: excludedFolders)
        guard ConfigSync.isValid(proposal.file, text) else { throw CocoaError(.fileReadCorruptFile) }
        if let local { try? Data(local.utf8).write(to: url.appendingPathExtension("bak"), options: .atomic) }
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
