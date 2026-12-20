import AutoMateCore
import AutoMateFiles
import AutoMateHazelImport
import AutoMateSources
import Foundation

public enum FilesCommandMode: Equatable, Sendable {
    case validate
    /// Podgląd: co by się stało; niczego nie zmienia i nie dotyka prawdziwego dziennika.
    case plan(folder: String?)
    /// Wykonanie; folder w trybie podglądu jest tylko podglądany.
    case run(folder: String?)
    /// Punkt odniesienia: wszystkie dziś istniejące pliki folderu liczą się jako już przetworzone przez włączone reguły (jak w Hazelu, gdzie
    /// stare pliki nie wyzwalają reguł ponownie). Zapisuje w prawdziwym dzienniku; do pliku reguł nie dotyka.
    case baseline(folder: String?)
    /// Raport z importu reguł Hazela (`.hazelrules`); z `folder` także zapis do `file-rules.yaml` (zawsze w trybie podglądu).
    case importHazel(file: String, folder: String?)
    /// Cała biblioteka Hazela (`*.hazelrules` w katalogu): foldery odnajdywane po nazwie pliku (`<dev>-<i-węzeł>`); z `apply` zapis do `file-rules.yaml`.
    case importHazelLibrary(directory: String?, apply: Bool)
}

public struct FilesCommandOutput: Equatable, Sendable {
    public var lines: [String]
    public var exitCode: Int32
}

/// Polecenia `automate --files-validate | --files-plan [folder] | --files-run [folder]`: sprawdzenie zgodności reguł plikowych z linii
/// poleceń, bez GUI i bez demona. Kody wyjścia jak przy `--validate`: 65 błąd pliku, 66 brak pliku, 64 zły argument.
public enum FilesCommand {
    public static func execute(
        _ mode: FilesCommandMode, rulesURL: URL, historyURL: URL, listing: any VolumeListing = SystemVolumeListing(),
        identities: VolumeIdentityStore? = nil
    ) -> FilesCommandOutput {
        if case .importHazel(let file, let folder) = mode { return importHazel(file, folder: folder, rulesURL: rulesURL) }
        if case .importHazelLibrary(let directory, let apply) = mode { return importLibrary(directory, apply: apply, rulesURL: rulesURL) }
        let store = FileRuleStore(url: rulesURL)
        let set: FileRuleSet
        do {
            guard let text = try store.loadText() else {
                return FilesCommandOutput(lines: ["brak pliku reguł plikowych: \(rulesURL.path)"], exitCode: 66)
            }
            set = try FileRuleFile.parse(yaml: text)
        } catch {
            return FilesCommandOutput(lines: ["błąd reguł plikowych (\(rulesURL.path)): \(error)"], exitCode: 65)
        }
        let problems = set.savingProblems
        if !problems.isEmpty {
            return FilesCommandOutput(lines: ["błąd reguł plikowych (\(rulesURL.path)):"] + problems.map { "  \($0)" }, exitCode: 65)
        }
        switch mode {
        case .importHazel, .importHazelLibrary: return FilesCommandOutput(lines: [], exitCode: 64)          // obsłużone wyżej
        case .validate: return validation(set)
        case .baseline(let selector): return baseline(set, selector: selector, historyURL, listing)
        case .plan(let selector): return process(set, selector: selector, execute: false, historyURL, listing, identities)
        case .run(let selector): return process(set, selector: selector, execute: true, historyURL, listing, identities)
        }
    }

    // MARK: - Import z Hazela

    private static func importHazel(_ file: String, folder: String?, rulesURL: URL) -> FilesCommandOutput {
        let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
        guard size <= HazelRules.maxFileBytes, let data = try? Data(contentsOf: url) else {
            return FilesCommandOutput(lines: ["nie można odczytać (albo plik jest większy niż \(HazelRules.maxFileBytes / 1_048_576) MB): \(url.path)"], exitCode: 66)
        }
        var result: HazelImportResult
        do { result = try HazelRules.parse(data) } catch {
            return FilesCommandOutput(lines: ["to nie jest eksport reguł Hazela (\(url.lastPathComponent)): \(error)"], exitCode: 65)
        }
        var extra: [String] = []
        if let local = HazelLocalSettings.companion(of: url), let settings = try? HazelLocalSettings.parse(Data(contentsOf: local)) {
            result = result.applying(active: settings.active)
            extra += settingsNotes(settings)
        }
        var lines = report(result) + extra
        guard let folder else {
            return FilesCommandOutput(lines: lines + ["(tylko raport: podaj folder, żeby zapisać reguły w pliku reguł)"], exitCode: 0)
        }
        do {
            let added = try store(result.rules, into: folder, rulesURL: rulesURL)
            lines.append("zapisano \(added) z \(result.rules.count) reguł w \(rulesURL.path); stan „włączona” jak w Hazelu, ale tylko w folderze w trybie podglądu "
                + "(reguły w folderze, który już wykonuje akcje, wchodzą wyłączone). Folder nowo dodany startuje w trybie podglądu.")
        } catch {
            return FilesCommandOutput(lines: lines + ["nie zapisano: \(error)"], exitCode: 65)
        }
        return FilesCommandOutput(lines: lines, exitCode: 0)
    }

    /// Opcje folderu z Hazela, których autoMate nie ma na poziomie folderu: informacja, czym je zastąpić.
    static func settingsNotes(_ settings: HazelLocalSettings) -> [String] {
        var notes: [String] = []
        if settings.purgeDuplicates == true {
            notes.append("uwaga: w Hazelu folder odrzucał duplikaty; w autoMate to opcja akcji „Przenieś”: „Wyrzuć nowy plik, jeśli w celu jest identyczny”")
        }
        if settings.purgePartialDownloads == true {
            notes.append("uwaga: w Hazelu folder usuwał niepełne pobrania; autoMate ich nie kasuje (pomija pliki w trakcie pobierania), dodaj regułę, jeśli tego chcesz")
        }
        return notes
    }

    private static func importLibrary(_ directory: String?, apply: Bool, rulesURL: URL) -> FilesCommandOutput {
        let url = directory.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? HazelLibrary.defaultDirectory
        let entries = HazelLibrary.scan(directory: url)
        guard !entries.isEmpty else { return FilesCommandOutput(lines: ["brak plików .hazelrules w \(url.path)"], exitCode: 66) }
        var lines: [String] = []
        var saved = 0
        for entry in entries {
            let name = entry.file.lastPathComponent
            guard let data = try? Data(contentsOf: entry.file), data.count <= HazelRules.maxFileBytes, var result = try? HazelRules.parse(data) else {
                lines.append("[BŁĄD] \(name): nie do odczytu albo to nie eksport Hazela"); continue
            }
            var hint = ""
            if let local = HazelLocalSettings.companion(of: entry.file), let settings = try? HazelLocalSettings.parse(Data(contentsOf: local)) {
                result = result.applying(active: settings.active)
                hint = settings.rulesFileName.map { " (w Hazelu: „\($0)”)" } ?? ""
            }
            let enabledCount = result.rules.filter(\.enabled).count
            let ready = result.rules.count - result.needsAttention
            guard let folder = entry.folderPath else {
                lines.append("[BRAK FOLDERU] \(name)\(hint): \(result.rules.count) reguł (gotowych \(ready), włączonych \(enabledCount)); zaimportuj ręcznie: --files-import \(entry.file.path) <folder>")
                continue
            }
            lines.append("[ok] \(safe(folder))\(hint): \(result.rules.count) reguł (gotowych \(ready), włączonych \(enabledCount), do poprawki \(result.needsAttention))")
            if apply {
                do { saved += try store(result.rules, into: folder, rulesURL: rulesURL) } catch { lines.append("    nie zapisano: \(error)") }
            }
        }
        lines.append(apply ? "zapisano \(saved) reguł w \(rulesURL.path); wszystkie WYŁĄCZONE, nowe foldery w trybie podglądu"
                           : "(tylko raport: dodaj --apply, żeby zapisać w pliku reguł)")
        return FilesCommandOutput(lines: lines, exitCode: 0)
    }

    /// Nazwy i uwagi pochodzą z nieufnego pliku: bez znaków sterujących (sekwencje ANSI maskowałyby raport) i z limitem długości.
    static func safe(_ text: String, limit: Int = 200) -> String {
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.filter { !($0.value < 0x20 || (0x7F...0x9F).contains($0.value)) }))
        return cleaned.count > limit ? String(cleaned.prefix(limit)) + "…" : cleaned
    }

    private static func report(_ result: HazelImportResult) -> [String] {
        var lines: [String] = []
        for rule in result.rules {
            let notes = result.notes.filter { $0.rule == rule.name }
            if rule.enabled {
                lines.append("[ok] \(safe(rule.name))")
            } else {
                let reasons = notes.filter { $0.severity == .blocking }.map(\.message).joined(separator: "; ")
                lines.append("[WYMAGA POPRAWKI] \(safe(rule.name)): \(safe(reasons, limit: 400))")
            }
            for note in notes where note.severity == .info { lines.append("    uwaga: \(safe(note.message))") }
        }
        let ready = result.rules.count - result.needsAttention
        lines.append("razem \(result.rules.count) reguł: gotowych \(ready), wymaga poprawki \(result.needsAttention) (wyłączone i zablokowane warunkiem „nigdy”)")
        return lines
    }

    /// Dopisuje reguły do folderu (tworzy go w trybie podglądu); reguły o nazwach już obecnych w folderze są pomijane, więc ponowny
    /// import niczego nie dubluje. Zwraca liczbę dopisanych reguł.
    private static func store(_ rules: [FileRule], into folder: String, rulesURL: URL) throws -> Int {
        let store = FileRuleStore(url: rulesURL)
        var set = try store.load()
        let path = ((folder as NSString).expandingTildeInPath as NSString).standardizingPath
        let index = set.folders.firstIndex { (($0.path as NSString).expandingTildeInPath as NSString).standardizingPath == path }
            ?? { set.folders.append(WatchedFolder(path: folder, previewOnly: true)); return set.folders.count - 1 }()
        // Stan „włączona” z Hazela jest zachowany **tylko w folderze w trybie podglądu** (nic się nie wykona, dopóki użytkownik świadomie nie wyjdzie
        // z podglądu); w folderze, który już wykonuje akcje, importowane reguły (cudze, mogą mieć skrypty) wchodzą wyłączone.
        // Pomijamy tylko reguły o tej samej TREŚCI co obecne (nazwy mogą się powtarzać, jak w Hazelu).
        let keepsEnabled = set.folders[index].previewOnly
        var known = set.folders[index].rules
        var fresh: [FileRule] = []
        for rule in rules where !known.contains(where: { $0.sameDefinition(as: rule) }) {
            var imported = rule
            imported.enabled = rule.enabled && keepsEnabled
            known.append(imported)
            fresh.append(imported)
        }
        set.folders[index].rules += fresh
        try store.save(set)
        return fresh.count
    }

    /// Dla każdego pliku w folderze (bez śmieci systemowych) i każdej włączonej reguły zapisuje „pasowała teraz”, więc reguła zadziała
    /// dopiero na pliku nowym albo zmienionym po tej chwili. Folder bez wskazania: wszystkie włączone. Nic nie zmienia na plikach.
    private static func baseline(_ set: FileRuleSet, selector: String?, _ historyURL: URL, _ listing: any VolumeListing) -> FilesCommandOutput {
        let chosen = select(set.folders, selector)
        guard !chosen.isEmpty else {
            return FilesCommandOutput(lines: ["nie ma takiego folderu: \(selector ?? "(żaden nie jest włączony)")"], exitCode: 64)
        }
        let resolved = VolumeFolders.resolve(chosen, listing: listing, identities: nil)
        var lines: [String] = []
        for folder in chosen {
            if let reason = resolved.unavailable[folder.id] { lines.append("\(folder.path): pominięty (\(reason))") }
        }
        do {
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let history = try FileHistoryStore(path: historyURL.path)
            let now = Date()
            for folder in resolved.folders {
                // Reguły z warunkiem wiekowym („w ciągu ostatnich”, „dzisiaj”) działają z upływem czasu na istniejących plikach (np. „starsze niż 9 dni → Kosz”),
                // więc znacznik zablokowałby je na zawsze: ich nie oznaczamy.
                let rules = folder.rules.filter { rule in
                    rule.enabled && !rule.conditions.leaves.contains { $0.op == .inLast || $0.op == .isToday }
                }
                let root = ((folder.path as NSString).expandingTildeInPath as NSString).standardizingPath
                let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
                var marked = 0
                for name in names where SystemFileFilter.classify(name: name) == .process {
                    guard let identity = FileIdentity.of(path: root + "/" + name) else { continue }
                    for rule in rules { try history.setMatched(rule: rule.id, identity: identity, at: now); marked += 1 }
                }
                lines.append("\(folder.path): \(names.count) elementów, reguł oznaczanych \(rules.count), zapisano \(marked) znaczników")
            }
        } catch {
            return FilesCommandOutput(lines: lines + ["nie zapisano: \(error)"], exitCode: 70)
        }
        return FilesCommandOutput(lines: lines, exitCode: 0)
    }

    private static func validation(_ set: FileRuleSet) -> FilesCommandOutput {
        let rules = set.folders.flatMap(\.rules)
        let line = "reguły plikowe OK: \(set.folders.count) folderów (włączonych \(set.folders.filter(\.enabled).count)), "
            + "\(rules.count) reguł (wyłączonych \(rules.filter { !$0.enabled }.count), zablokowanych \(rules.filter(\.isBlocked).count))"
        return FilesCommandOutput(lines: [line], exitCode: 0)
    }

    /// Folder wskazany ścieżką albo początkiem identyfikatora; bez wskazania: wszystkie włączone.
    private static func select(_ folders: [WatchedFolder], _ selector: String?) -> [WatchedFolder] {
        guard let selector, !selector.isEmpty else { return folders.filter(\.enabled) }
        let path = ((selector as NSString).expandingTildeInPath as NSString).standardizingPath
        return folders.filter {
            ((($0.path as NSString).expandingTildeInPath as NSString).standardizingPath) == path
                || $0.id.uuidString.lowercased().hasPrefix(selector.lowercased())
        }
    }

    private static func process(
        _ set: FileRuleSet, selector: String?, execute: Bool, _ historyURL: URL, _ listing: any VolumeListing, _ identities: VolumeIdentityStore?
    ) -> FilesCommandOutput {
        let chosen = select(set.folders, selector)
        guard !chosen.isEmpty else {
            return FilesCommandOutput(lines: ["nie ma takiego folderu: \(selector ?? "(żaden nie jest włączony)")"], exitCode: 64)
        }
        let resolved = VolumeFolders.resolve(chosen, listing: listing, identities: execute ? identities : nil)
        var lines: [String] = []
        for folder in chosen {
            if let reason = resolved.unavailable[folder.id] { lines.append("\(folder.path): pominięty (\(reason))") }
        }
        guard !resolved.folders.isEmpty else { return FilesCommandOutput(lines: lines, exitCode: 0) }
        do {
            let (history, cleanup) = try openHistory(historyURL, readOnlyCopy: !execute)
            defer { cleanup() }
            let engine = FileRuleEngine(
                folders: resolved.folders, processor: FileRuleProcessor(history: history), history: history,
                watcher: NeverWatches(), environment: NoEnvironment())
            for folder in resolved.folders {
                let preview = !execute || folder.previewOnly
                if execute, folder.previewOnly { lines.append("\(folder.path): folder w trybie podglądu (preview_only), nic nie zmieniono") }
                let results = engine.runNow(folderID: folder.id, dryRun: preview)
                lines += FilePlanReport.lines(for: results, in: folder)
                lines.append(FilePlanReport.summary(for: results, in: folder))
            }
        } catch {
            return FilesCommandOutput(lines: lines + ["nie można otworzyć dziennika: \(error)"], exitCode: 70)
        }
        return FilesCommandOutput(lines: lines, exitCode: 0)
    }

    /// Plan pracuje na kopii dziennika (żeby „data ostatniego dopasowania” się zgadzała, a prawdziwy dziennik nie dostał wpisów podglądu).
    private static func openHistory(_ url: URL, readOnlyCopy: Bool) throws -> (FileHistoryStore, () -> Void) {
        guard readOnlyCopy else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return (try FileHistoryStore(path: url.path), {})
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return (try FileHistoryStore(path: ":memory:"), {}) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("automate-plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(url.lastPathComponent + suffix))
            }
        }
        let copy = directory.appendingPathComponent(url.lastPathComponent)
        return (try FileHistoryStore(path: copy.path), { try? FileManager.default.removeItem(at: directory) })
    }
}

/// Silnik użyty tylko do `runNow` nigdy niczego nie obserwuje.
private struct NeverWatches: FolderWatching {
    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        throw SourceError.unavailable("polecenie jednorazowe nie obserwuje folderów")
    }
}

private struct NoEnvironment: TimeEnvironmentProviding {
    func start(onChange: @escaping @Sendable () -> Void) {}
    func stop() {}
}
