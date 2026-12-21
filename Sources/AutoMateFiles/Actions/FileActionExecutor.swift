import AutoMateCore
import Foundation

/// Wynik jednej zaplanowanej akcji.
public struct ActionOutcome: Equatable, Sendable {
    public var planned: PlannedAction
    /// `nil`, gdy akcja nie zostawia śladu w historii (`noChange`, `notReached`).
    public var status: HistoryStatus?
    public var message: String?
    public var resultPath: String?
    public var historyID: Int64?

    public init(planned: PlannedAction, status: HistoryStatus?, message: String? = nil, resultPath: String? = nil, historyID: Int64? = nil) {
        self.planned = planned
        self.status = status
        self.message = message
        self.resultPath = resultPath
        self.historyID = historyID
    }
}

/// Dane do cofnięcia, których nie da się odtworzyć ze ścieżek (poprzednie tagi i etykieta).
struct UndoPayload: Codable, Equatable {
    var previousTags: [String]?
    var previousLabel: Int?
    /// Stan po akcji: cofanie rusza tylko to, co sama akcja zmieniła (późniejsze zmiany użytkownika zostają).
    var appliedTags: [String]?
    var appliedLabel: Int?
    var previousComment: String?
    var appliedComment: String?
    /// Poprzednia i nowa wartość flagi (blokada, ukryte rozszerzenie).
    var previousFlag: Bool?
    var appliedFlag: Bool?
}

/// Wykonuje plan akcji na jednym pliku i zapisuje każdy krok w dzienniku.
///
/// Zasady bezpieczeństwa: nigdy nie nadpisuje (kolizja zajęta w międzyczasie = błąd tej akcji); błąd akcji kończy resztę reguły
/// dla pliku; przed każdą akcją sprawdza, czy plik wciąż jest tam, gdzie plan zakładał; kasowanie to wyłącznie Kosz; tryb
/// podglądu (`dryRun`) niczego nie zmienia, tylko zapisuje „zaplanowano”.
public final class FileActionExecutor: @unchecked Sendable {
    static let processTimeout: TimeInterval = 120

    private let operations: any FileOperating
    private let runner: any FileProcessRunning
    private let history: FileHistoryStore
    private let now: @Sendable () -> Date
    private let photos: any PhotoImporting
    /// Katalog domowy, w którym leży Kosz (`~/.Trash`); testy podają piaskownicę.
    private let trashHome: String

    public init(
        operations: any FileOperating = LiveFileOperations(), runner: any FileProcessRunning = SystemFileProcessRunner(),
        history: FileHistoryStore, photos: any PhotoImporting = SystemPhotoImporter(), now: @escaping @Sendable () -> Date = { Date() },
        trashHome: String = NSHomeDirectory()
    ) {
        self.trashHome = trashHome
        self.operations = operations
        self.photos = photos
        self.runner = runner
        self.history = history
        self.now = now
    }

    public func execute(
        _ plan: [PlannedAction], rule: FileRule, folderID: UUID, batchID: UUID = UUID(), dryRun: Bool
    ) -> [ActionOutcome] {
        var outcomes: [ActionOutcome] = []
        var stopped = false
        for planned in plan {
            if stopped {
                outcomes.append(ActionOutcome(planned: planned, status: nil))
                continue
            }
            let context = Context(rule: rule, folderID: folderID, batchID: batchID)
            switch planned.status {
            case .noChange, .notReached:
                outcomes.append(ActionOutcome(planned: planned, status: nil))
            case .skipped(let message), .blocked(let message):
                outcomes.append(record(planned, .skipped, message: message, context))
            case .willRun:
                let outcome = dryRun ? record(planned, .previewed, message: planned.note, context) : perform(planned, context)
                outcomes.append(outcome)
                if outcome.status == .failed { stopped = true }
            }
        }
        return outcomes
    }

    private struct Context {
        var rule: FileRule
        var folderID: UUID
        var batchID: UUID
    }

    // MARK: - Dziennik

    @discardableResult
    private func record(
        _ planned: PlannedAction, _ status: HistoryStatus, message: String?, _ context: Context, resultPath: String? = nil,
        identity: FileIdentity? = nil, undoable: Bool = false, payload: UndoPayload? = nil
    ) -> ActionOutcome {
        let entry = HistoryEntry(
            timestamp: now(), batchID: context.batchID, folderID: context.folderID, ruleID: context.rule.id, ruleName: context.rule.name,
            action: planned.action.kindName, sourcePath: planned.source, destinationPath: resultPath ?? planned.destination, status: status,
            message: message, resultIdentity: identity, undoable: undoable,
            undoPayload: payload.flatMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) })
        let id = try? history.append(entry)
        return ActionOutcome(planned: planned, status: status, message: message, resultPath: resultPath ?? planned.destination, historyID: id)
    }

    private func record(_ planned: PlannedAction, _ status: HistoryStatus, message: String?, _ context: Context) -> ActionOutcome {
        record(planned, status, message: message, context, resultPath: nil, identity: nil, undoable: false, payload: nil)
    }

    private func failed(_ planned: PlannedAction, _ error: any Error, _ context: Context) -> ActionOutcome {
        record(planned, .failed, message: Self.describe(error), context)
    }

    static func describe(_ error: any Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteFileExistsError { return L("Cel już istnieje (nic nie nadpisano).") }
        return ns.localizedDescription
    }

    // MARK: - Wykonanie

    private func perform(_ planned: PlannedAction, _ context: Context) -> ActionOutcome {
        guard operations.exists(planned.source) else {
            return record(planned, .failed, message: L("Plik zniknął przed wykonaniem akcji."), context)
        }
        do {
            // Plik odrzucony (kolizja z polityką „wyrzuć” albo duplikat): idzie do Kosza zamiast na miejsce docelowe; da się go stamtąd odzyskać.
            if planned.discardsSource {
                let identity = operations.identity(of: planned.source)
                let trashed = try operations.trash(planned.source)
                _ = try? history.forgetRemovedFile(planned.source, identity: identity)
                return success(planned, context, result: trashed.isEmpty ? nil : trashed, undoable: !trashed.isEmpty, message: planned.note)
            }
            switch planned.action {
            case .move, .rename, .sortIntoSubfolder:
                guard let destination = planned.destination else { throw ExecutionError(L("Brak celu przeniesienia.")) }
                try operations.createDirectory((destination as NSString).deletingLastPathComponent)
                let identityBefore = operations.identity(of: planned.source)
                try replacing(planned) { try operations.move(planned.source, to: destination) }
                relocateMemory(from: planned.source, to: destination, identityBefore: identityBefore, context)
                // po zastąpieniu cofnięcie nie przywróci starego pliku z Kosza, więc ruchu nie oznaczamy jako cofalnego
                return success(planned, context, result: destination, undoable: planned.replaces == nil, message: planned.note)

            case .copy:
                guard let destination = planned.destination else { throw ExecutionError(L("Brak celu kopii.")) }
                try operations.createDirectory((destination as NSString).deletingLastPathComponent)
                try replacing(planned) { try operations.copy(planned.source, to: destination) }
                rememberOutput(destination, context)
                return success(planned, context, result: destination, undoable: false)       // kopia to niezależny plik

            case .trash:
                let identity = operations.identity(of: planned.source)
                let trashed = try operations.trash(planned.source)
                _ = try? history.forgetRemovedFile(planned.source, identity: identity)
                return success(planned, context, result: trashed.isEmpty ? nil : trashed, undoable: !trashed.isEmpty)

            case .deleteFromTrash:
                // Druga linia obrony: plan mógł się zestarzeć. Rozwiązujemy dowiązania w folderze nadrzędnym, żeby dowiązanie
                // ułożone w Koszu nie wyprowadziło kasowania poza niego.
                let parent = ((planned.source as NSString).deletingLastPathComponent as NSString).resolvingSymlinksInPath
                let real = parent + "/" + (planned.source as NSString).lastPathComponent
                guard TrashLocation.contains(planned.source, home: trashHome), TrashLocation.contains(real, home: trashHome) else {
                    throw ExecutionError(L("Odmowa: element nie leży w Koszu, więc nie zostanie usunięty na stałe."))
                }
                let identity = operations.identity(of: planned.source)
                try operations.deletePermanently(planned.source)
                _ = try? history.forgetRemovedFile(planned.source, identity: identity)
                return success(planned, context, result: nil, undoable: false, message: L("usunięto trwale"))

            case .setColorLabel(let label):
                let previous = operations.colorLabel(at: planned.source)
                if previous == label.number { return ActionOutcome(planned: planned, status: nil) }
                try operations.setColorLabel(label.number, at: planned.source)
                return success(planned, context, result: nil, identityPath: planned.source, undoable: true,
                    payload: UndoPayload(previousLabel: previous, appliedLabel: label.number), message: "etykieta \(label.number)")

            case .addTags(let tags), .removeTags(let tags):
                // Liczone na aktualnych tagach pliku, nie na planie: plan mógł się zestarzeć.
                let previous = operations.tags(at: planned.source)
                let updated: [String]
                if case .addTags = planned.action {
                    updated = previous + tags.filter { tag in !previous.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
                } else {
                    updated = previous.filter { tag in !tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
                }
                if updated == previous { return ActionOutcome(planned: planned, status: nil) }
                try operations.setTags(updated, at: planned.source)
                return success(planned, context, result: nil, identityPath: planned.source, undoable: true,
                    payload: UndoPayload(previousTags: previous, appliedTags: updated), message: updated.joined(separator: ", "))

            case .unarchive:
                return try unarchive(planned, context)

            case .open(let target, let bringToFront):
                var arguments: [String] = []
                if !bringToFront { arguments.append("-g") }                          // bez wysuwania aplikacji na pierwszy plan
                if case .bundleIdentifier(let id) = target { arguments += ["-b", id] }
                arguments.append(planned.source)
                let result = try runner.run("/usr/bin/open", arguments, timeout: 30)
                guard result.status == 0 else { throw ExecutionError(result.timedOut ? L("Otwarcie przekroczyło limit czasu.") : L("Nie udało się otworzyć pliku: \(result.output)")) }
                return success(planned, context, result: nil, undoable: false)

            case .runShortcut(let name):
                let result = try runner.run("/usr/bin/shortcuts", ["run", name, "--input-path", planned.source], timeout: Self.processTimeout)
                return try scriptOutcome(result, what: L("Skrót „\(name)”"), planned, context)

            case .runScript(let script):
                return try runScript(script, planned, context)

            case .importToPhotos(let album):
                try photos.importFile(at: planned.source, album: album)
                return success(planned, context, result: nil, undoable: false, message: album.map { L("album „\($0)”") })

            case .system(let system):
                return try performSystem(system, planned, context)
            }
        } catch {
            return failed(planned, error, context)
        }
    }

    // MARK: - Akcje systemowe

    /// Komentarz Findera to atrybut rozszerzony (binarny plist z tekstem); pusty tekst usuwa atrybut.
    static func writeComment(_ text: String, at path: String) throws {
        let name = SystemFileAttributes.commentKey
        if text.isEmpty {
            if removexattr(path, name, XATTR_NOFOLLOW) != 0, errno != ENOATTR { throw ExecutionError(L("Nie można usunąć komentarza (\(String(cString: strerror(errno))))")) }
            return
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: text, format: .binary, options: 0)
        let status = plist.withUnsafeBytes { setxattr(path, name, $0.baseAddress, plist.count, 0, XATTR_NOFOLLOW) }
        guard status == 0 else { throw ExecutionError(L("Nie można zapisać komentarza (\(String(cString: strerror(errno))))")) }
    }

    private func performSystem(_ system: SystemAction, _ planned: PlannedAction, _ context: Context) throws -> ActionOutcome {
        let path = planned.source
        let url = URL(fileURLWithPath: path)
        switch system {
        case .addComment(let text):
            let previous = SystemFileAttributes.stringAttribute(SystemFileAttributes.commentKey, at: path) ?? ""
            try Self.writeComment(text, at: path)
            return success(planned, context, result: nil, identityPath: path, undoable: true, payload: UndoPayload(previousComment: previous, appliedComment: text), message: L("komentarz"))
        case .setExtensionHidden(let hidden):
            let previous = (try? url.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension) ?? false
            try (url as NSURL).setResourceValue(hidden, forKey: .hasHiddenExtensionKey)
            return success(planned, context, result: nil, identityPath: path, undoable: true, payload: UndoPayload(previousFlag: previous, appliedFlag: hidden),
                           message: hidden ? L("rozszerzenie ukryte") : L("rozszerzenie widoczne"))
        case .setLocked(let locked):
            let previous = (try? url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) ?? false
            try (url as NSURL).setResourceValue(locked, forKey: .isUserImmutableKey)
            return success(planned, context, result: nil, identityPath: path, undoable: true, payload: UndoPayload(previousFlag: previous, appliedFlag: locked),
                           message: locked ? L("zablokowany") : L("odblokowany"))
        case .archive:
            guard let destination = planned.destination else { throw ExecutionError(L("Brak celu archiwum.")) }
            try requireFree(destination)
            let result = try runner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", path, destination], timeout: 600)
            guard result.status == 0 else { try? FileManager.default.removeItem(atPath: destination); throw ExecutionError(L("Nie udało się spakować: \(result.output)")) }
            rememberOutput(destination, context)
            return success(planned, context, result: nil, undoable: false, message: destination)
        case .showInFinder:
            let result = try runner.run("/usr/bin/open", ["-R", path], timeout: 30)
            guard result.status == 0 else { throw ExecutionError(L("Nie udało się pokazać w Finderze: \(result.output)")) }
            return success(planned, context, result: nil, undoable: false)
        case .makeAlias:
            guard let destination = planned.destination else { throw ExecutionError(L("Brak celu aliasu.")) }
            try requireFree(destination)
            try operations.createDirectory((destination as NSString).deletingLastPathComponent)
            let data = try url.bookmarkData(options: .suitableForBookmarkFile)
            try URL.writeBookmarkData(data, to: URL(fileURLWithPath: destination))
            rememberOutput(destination, context)
            return success(planned, context, result: nil, undoable: false, message: destination)
        case .importToMusic, .importToTV:
            let app = system == .importToMusic ? "Music" : "TV"
            let script = "on run argv\n tell application \"\(app)\" to add (POSIX file (item 1 of argv))\nend run"
            let result = try runner.run("/usr/bin/osascript", ["-e", script, "--", path], timeout: 60)
            guard result.status == 0 else { throw ExecutionError(L("Import do \(app) nie powiódł się: \(result.output)")) }
            return success(planned, context, result: nil, undoable: false, message: L("import do \(app)"))
        case .runAutomator(let workflow):
            let expanded = (workflow as NSString).expandingTildeInPath
            guard operations.exists(expanded) else { throw ExecutionError(L("Nie ma workflow: \(expanded)")) }
            if let problem = ExternalCodeSafety.problem(atPath: expanded) { throw ExecutionError(L("Workflow nie uruchomiony: \(problem)")) }
            let result = try runner.run("/usr/bin/automator", ["-i", path, expanded], timeout: Self.processTimeout)
            guard result.status == 0 else { throw ExecutionError(L("Workflow zakończył się błędem (kod \(result.status)): \(result.output)")) }
            return success(planned, context, result: nil, undoable: false)
        case .pause(let seconds):
            Thread.sleep(forTimeInterval: TimeInterval(min(max(seconds, 1), SystemAction.maxPause)))
            return success(planned, context, result: nil, undoable: false, message: "czekano \(seconds) s")
        case .notify(let title, let body):
            func fill(_ text: String) -> String {
                text.replacingOccurrences(of: "{fileName}", with: url.lastPathComponent).replacingOccurrences(of: "{name}", with: url.deletingPathExtension().lastPathComponent)
                    .replacingOccurrences(of: "{extension}", with: url.pathExtension).replacingOccurrences(of: "{folder}", with: url.deletingLastPathComponent().lastPathComponent)
            }
            let script = "on run argv\n display notification (item 2 of argv) with title (item 1 of argv)\nend run"
            let result = try runner.run("/usr/bin/osascript", ["-e", script, "--", fill(title), fill(body)], timeout: 30)
            guard result.status == 0 else { throw ExecutionError(L("Powiadomienie nie powiodło się: \(result.output)")) }
            return success(planned, context, result: nil, undoable: false)
        case .ignore:
            return success(planned, context, result: nil, undoable: false, message: L("plik pominięty"))
        case .syncTo:
            guard let destination = planned.destination else { throw ExecutionError(L("Brak celu synchronizacji.")) }
            let parent = (destination as NSString).deletingLastPathComponent
            try operations.createDirectory(parent)
            // rsync bez powłoki; `-a` zachowuje atrybuty, `--update` pomija nowsze pliki w celu, brak `--delete`; folder z końcowym `/` kopiuje zawartość.
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            let args = isDirectory.boolValue ? ["-a", "--update", path + "/", destination + "/"] : ["-a", "--update", path, destination]
            let result = try runner.run("/usr/bin/rsync", args, timeout: 3600)
            guard result.status == 0 else { throw ExecutionError(L("Synchronizacja nie powiodła się (kod \(result.status)): \(result.output)")) }
            rememberOutput(destination, context)
            return success(planned, context, result: nil, undoable: false, message: destination)
        case .upload(let url):
            if let problem = SystemAction.uploadProblem(url) { throw ExecutionError(problem) }
            // Zwykłe ftp wysyła login i hasło z ~/.netrc oraz plik otwartym tekstem: odmawiamy, zostają ftps, sftp i https.
            if URLComponents(string: url)?.scheme?.lowercased() == "ftp" {
                throw ExecutionError(L("Zwykłe ftp wysyła hasło bez szyfrowania: użyj adresu ftps:// albo sftp://."))
            }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            guard !isDirectory.boolValue else { throw ExecutionError(L("Wysyłać można tylko pliki (spakuj folder akcją „Spakuj”).")) }
            let target = url.hasSuffix("/") ? url : url + "/"
            let result = try runner.run("/usr/bin/curl", ["--fail", "--silent", "--show-error", "--netrc-optional", "--proto", "=https,ftps,sftp", "--max-time", "600", "-T", path, "--", target], timeout: 620)
            guard result.status == 0 else { throw ExecutionError(L("Wysyłka nie powiodła się (kod \(result.status)): \(result.output)")) }
            return success(planned, context, result: nil, undoable: false, message: L("wysłano na \(url)"))
        case .runRulesOnContents:
            return success(planned, context, result: nil, undoable: false, message: L("zawartość przetwarzana przez reguły folderu"))
        }
    }

    // MARK: - Skrypty

    /// Najwyżej tyle znaków wyjścia skryptu trafia do dziennika.
    static let scriptOutputLimit = 2000

    private func runScript(_ script: ScriptAction, _ planned: PlannedAction, _ context: Context) throws -> ActionOutcome {
        let directory = (planned.source as NSString).deletingLastPathComponent
        let environment = ["AUTOMATE_FILE": planned.source, "AUTOMATE_FOLDER": directory, "AUTOMATE_RULE": context.rule.name]
        let prepared = try prepare(script)
        defer { prepared.cleanup() }
        var arguments: [String] = []
        let executable: String
        var direct = false
        switch script.language {
        case .shell:
            if case .file = script.body, ExternalCodeSafety.runsItself(prepared.path) {
                executable = prepared.path                                     // własny interpreter z `#!`
                direct = true
            } else {
                executable = script.shell
            }
        case .appleScript:
            executable = "/usr/bin/osascript"
        case .javaScript:
            executable = "/usr/bin/osascript"
            arguments += ["-l", "JavaScript"]
        }
        arguments += direct ? [planned.source] : [prepared.path, planned.source]
        let result = try runner.run(executable, arguments, environment: environment, timeout: Self.processTimeout)
        let what = script.language == .shell ? L("Skrypt powłoki") : script.language == .appleScript ? "AppleScript" : "JavaScript"
        return try scriptOutcome(result, what: what, planned, context)
    }

    /// Skrypt z reguły ląduje w prywatnym pliku tymczasowym (0700, w osobnym katalogu 0700), a plik skryptu jest używany na miejscu.
    private func prepare(_ script: ScriptAction) throws -> (path: String, cleanup: () -> Void) {
        switch script.body {
        case .file(let raw):
            let path = (raw as NSString).expandingTildeInPath
            guard operations.exists(path) else { throw ExecutionError(L("Nie ma pliku skryptu: \(path)")) }
            if let problem = ExternalCodeSafety.problem(atPath: path) { throw ExecutionError(L("Skrypt nie uruchomiony: \(problem)")) }
            return (path, {})
        case .inline(let text):
            let directory = NSTemporaryDirectory() + "automate-scripts-\(UUID().uuidString)"
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let ext = script.language == .shell ? "sh" : script.language == .appleScript ? "applescript" : "js"
            let path = directory + "/script." + ext
            guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else {
                try? FileManager.default.removeItem(atPath: directory)
                throw ExecutionError(L("Nie można zapisać skryptu tymczasowego."))
            }
            return (path, { try? FileManager.default.removeItem(atPath: directory) })
        }
    }

    private func scriptOutcome(_ result: FileProcessResult, what: String, _ planned: PlannedAction, _ context: Context) throws -> ActionOutcome {
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = output.count > Self.scriptOutputLimit ? String(output.prefix(Self.scriptOutputLimit)) + "…" : output
        if result.timedOut { throw ExecutionError(L("\(what): przekroczono limit czasu.")) }
        guard result.status == 0 else {
            throw ExecutionError(L("\(what) zakończył się błędem (kod \(result.status))\(shown.isEmpty ? "" : ": \(shown)")"))
        }
        return success(planned, context, result: nil, undoable: false, message: shown.isEmpty ? nil : shown)
    }

    private struct ExecutionError: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// Polityka `replace`: stary plik w celu idzie do Kosza tuż przed umieszczeniem nowego (nic nie jest nadpisywane w miejscu).
    /// Gdy umieszczenie się nie uda, stary plik wraca z Kosza na swoje miejsce: cel nie może zostać pusty.
    private func replacing(_ planned: PlannedAction, place: () throws -> Void) throws {
        guard let existing = planned.replaces, operations.exists(existing) else { return try place() }
        let trashed = try operations.trash(existing)
        do {
            try place()
        } catch {
            if !trashed.isEmpty, !operations.exists(existing) { try? operations.move(trashed, to: existing) }
            throw error
        }
    }

    private func success(
        _ planned: PlannedAction, _ context: Context, result: String?, identityPath: String? = nil, undoable: Bool,
        payload: UndoPayload? = nil, message: String? = nil
    ) -> ActionOutcome {
        record(
            planned, .applied, message: message, context, resultPath: result,
            identity: (result ?? identityPath).flatMap(operations.identity(of:)),
            undoable: undoable, payload: payload)
    }

    /// Plan mógł się zestarzeć: cel, który w chwili planowania był wolny, mógł zostać zajęty. Nic nie nadpisujemy (a nieudane
    /// archiwum nie usunie wtedy cudzego pliku).
    private func requireFree(_ destination: String) throws {
        if operations.exists(destination) { throw ExecutionError(L("Cel już istnieje, nic nie nadpisano: \(destination)")) }
    }

    private func unarchive(_ planned: PlannedAction, _ context: Context) throws -> ActionOutcome {
        guard let destination = planned.destination else { throw ExecutionError(L("Brak celu rozpakowania.")) }
        let parent = (destination as NSString).deletingLastPathComponent
        try operations.createDirectory(parent)
        guard !operations.exists(destination) else { throw ExecutionError(L("Cel rozpakowania już istnieje (nic nie nadpisano).")) }
        try operations.createDirectory(destination)
        // `bsdtar` (libarchive) rozpoznaje zip, tar, gz, bz2, xz, 7z i odrzuca ścieżki wychodzące poza cel (`..`, bezwzględne).
        let result = try runner.run("/usr/bin/bsdtar", ["-xf", planned.source, "-C", destination], timeout: Self.processTimeout)
        guard result.status == 0, !result.timedOut else {
            try? operations.removeEmptyDirectory(destination)                       // sprzątamy tylko własny, pusty folder
            throw ExecutionError(result.timedOut ? L("Rozpakowanie przekroczyło limit czasu.") : L("Rozpakowanie nie powiodło się: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        rememberOutput(destination, context)
        return success(planned, context, result: destination, undoable: true)
    }

    // MARK: - Pamięć ścieżek

    /// Po przeniesieniu lub zmianie nazwy ścieżka docelowa jest wynikiem naszej akcji (`is_output`, bez odcisku) także wtedy, gdy plik miał
    /// wcześniej rekord: inaczej zdarzenie o nowej ścieżce uruchomiłoby reguły jeszcze raz (zapętlona zmiana nazwy, ping-pong folderów).
    /// Ten sam plik pod nową ścieżką (zmiana nazwy, przeniesienie w obrębie dysku) nie jest „wynikiem własnym”: przed pętlą chroni go
    /// „reguła raz na plik” (tożsamość się nie zmieniła), a pozostałe reguły folderu, także terminy wiekowe, mają go dalej widzieć.
    /// Nowy plik (przeniesienie między dyskami = kopia) zostaje oznaczony jak wynik kopii.
    private func relocateMemory(from source: String, to destination: String, identityBefore: FileIdentity?, _ context: Context) {
        _ = try? history.movePath(from: source, to: destination)
        let identityAfter = operations.identity(of: destination)
        // Na inny dysk plik trafia jako kopia z nowym numerem: dopasowania jadą z nim, inaczej reguły dwóch folderów na różnych
        // dyskach odbijałyby ten sam plik w nieskończoność.
        if let identityBefore, let identityAfter, identityBefore != identityAfter {
            try? history.copyMatches(from: identityBefore, to: identityAfter)
        }
        if identityBefore != nil && identityBefore == identityAfter {
            try? history.remember(PathRecord(
                path: destination, folderID: context.folderID, fingerprint: nil, identity: operations.identity(of: destination),
                isOutput: false, lastSeen: now()))
        } else {
            rememberOutput(destination, context)
        }
    }

    private func rememberOutput(_ path: String, _ context: Context) {
        try? history.remember(PathRecord(
            path: path, folderID: context.folderID, fingerprint: nil, identity: operations.identity(of: path), isOutput: true, lastSeen: now()))
    }
}
