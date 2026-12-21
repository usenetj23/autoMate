import AppKit
import AutoMateActions
import AutoMateApp
import AutoMateFiles
import AutoMateRules
import AutoMateSources
import AutoMateTriggers
import AutoMateUI
import CoreLocation
import Foundation
import UserNotifications

// Wiersze startowe („konfiguracja OK…”) mają być widoczne od razu także przy przekierowaniu do pliku (domyślnie stdout jest
// wtedy buforowany w całości i pojawia się dopiero przy wyjściu).
setvbuf(stdout, nil, _IOLBF, 0)

// automate [--config <plik>] [--validate] [--verbose] [--notify-test]
//          [--files-validate | --files-plan [folder] | --files-run [folder] | --files-baseline [folder] | --files-import <plik.hazelrules> [folder]]
var path = DefaultPaths.configuration
var validateOnly = false
var verbose = false
var notifyTest = false
var filesMode: FilesCommandMode?
/// Czytnik argumentów z podglądem: wartość opcjonalna to następny argument, o ile nie jest kolejną flagą.
struct ArgumentCursor {
    private let values: [String]
    private var index = 0
    init(_ values: [String]) { self.values = values }

    mutating func next() -> String? {
        guard index < values.count else { return nil }
        defer { index += 1 }
        return values[index]
    }

    mutating func nextValue() -> String? {
        guard index < values.count, !values[index].hasPrefix("--") else { return nil }
        defer { index += 1 }
        return values[index]
    }
}
var cursor = ArgumentCursor(Array(CommandLine.arguments.dropFirst()))
while let argument = cursor.next() {
    switch argument {
    case "--config":
        guard let value = cursor.nextValue() else {
            FileHandle.standardError.write(Data("brak wartości dla --config\n".utf8))
            exit(64)
        }
        path = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    case "--validate": validateOnly = true
    case "--verbose": verbose = true
    case "--notify-test": notifyTest = true
    case "--location-probe":
        // Diagnostyka Lokalizacji: stan zgody przed i po prośbie (wynik w $TMPDIR/automate-location.txt). Uruchamiaj przez `open -W -n … --args`.
        final class Delegate: NSObject, CLLocationManagerDelegate {}
        let delegate = Delegate()
        let manager = CLLocationManager()
        manager.delegate = delegate
        var out = "bundle: \(Bundle.main.bundleIdentifier ?? "(brak)")\nservices: \(CLLocationManager.locationServicesEnabled())\nprzed: \(manager.authorizationStatus.rawValue)\n"
        manager.requestWhenInUseAuthorization()
        RunLoop.main.run(until: Date().addingTimeInterval(15))
        out += "po: \(manager.authorizationStatus.rawValue)\n"
        try? out.write(toFile: NSTemporaryDirectory() + "automate-location.txt", atomically: true, encoding: .utf8)
        exit(0)
    case "--fda-probe":
        // Diagnostyka Pełnego dostępu do dysku: co z chronionych ścieżek da się odczytać z tożsamością aplikacji.
        let home = NSHomeDirectory()
        let paths = ["/Library/Application Support/com.apple.TCC/TCC.db", "/Library/Safari", "/Library/Mail", "/Library/Messages", "/Library/Containers/com.apple.stocks", "/Library/Application Support/AddressBook", "/Documents", "/Desktop"]
        var out = "bundle: \(Bundle.main.bundleIdentifier ?? "(brak)")\n"
        for rel in paths {
            let full = home + rel
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else { out += "\(rel): nie istnieje\n"; continue }
            if isDir.boolValue {
                do { _ = try FileManager.default.contentsOfDirectory(atPath: full); out += "\(rel): OK\n" } catch { out += "\(rel): \(error.localizedDescription)\n" }
            } else {
                out += "\(rel): \(FileHandle(forReadingAtPath: full) != nil ? "OK" : "odmowa")\n"
            }
        }
        try? out.write(toFile: NSTemporaryDirectory() + "automate-fda.txt", atomically: true, encoding: .utf8)
        exit(0)
    case "--files-validate": filesMode = .validate
    case "--files-plan": filesMode = .plan(folder: cursor.nextValue())
    case "--files-run": filesMode = .run(folder: cursor.nextValue())
    case "--files-baseline": filesMode = .baseline(folder: cursor.nextValue())
    case "--files-import":
        guard let file = cursor.nextValue() else {
            FileHandle.standardError.write(Data("brak pliku .hazelrules dla --files-import\n".utf8))
            exit(64)
        }
        filesMode = .importHazel(file: file, folder: cursor.nextValue())
    case "--files-import-library":
        let directory = cursor.nextValue()
        filesMode = .importHazelLibrary(directory: directory, apply: false)
    case "--apply":
        guard case .importHazelLibrary(let directory, _)? = filesMode else {
            FileHandle.standardError.write(Data("--apply działa tylko po --files-import-library\n".utf8))
            exit(64)
        }
        filesMode = .importHazelLibrary(directory: directory, apply: true)
    default:
        FileHandle.standardError.write(Data("""
            nieznany argument: \(argument)
            użycie: automate [--config <plik>] [--validate] [--verbose] [--notify-test] [--location-probe] [--fda-probe]
                             [--files-validate | --files-plan [folder] | --files-run [folder] | --files-baseline [folder]
                              | --files-import <plik.hazelrules> [folder] | --files-import-library [katalog] [--apply]]

            """.utf8))
        exit(64)
    }
}

// Reguły plikowe z linii poleceń: bez GUI i bez demona. Pliki leżą obok `config.yaml` (przy `--config` w tym samym katalogu).
let dataDirectory = path.deletingLastPathComponent()
if let filesMode {
    let output = FilesCommand.execute(
        filesMode, rulesURL: dataDirectory.appendingPathComponent("file-rules.yaml"),
        historyURL: dataDirectory.appendingPathComponent("file-history.sqlite"),
        identities: VolumeIdentityStore(url: dataDirectory.appendingPathComponent("volume-identities.json")))
    for line in output.lines {
        let text = Data((line + "\n").utf8)
        if output.exitCode == 0 { FileHandle.standardOutput.write(text) } else { FileHandle.standardError.write(text) }
    }
    exit(output.exitCode)
}

if notifyTest {
    // Diagnostyka powiadomień: wysyła jedno powiadomienie z tożsamością aplikacji i kończy.
    guard UserNotificationPoster.isAvailable else {
        FileHandle.standardError.write(Data("--notify-test wymaga uruchomienia z pakietu .app (Support/build-app.sh)\n".utf8))
        exit(69)
    }
    Task {
        do {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            print("bundle: \(Bundle.main.bundleIdentifier ?? "(brak)"), autoryzacja: \(settings.authorizationStatus.rawValue) "
                + "(0=nieustalona, 1=odmowa, 2=zgoda), alert: \(settings.alertSetting.rawValue), baner: \(settings.notificationCenterSetting.rawValue)")
            try await UserNotificationPoster().post(title: "autoMate", body: "Test powiadomień")
            print("powiadomienie wysłane")
            try await Task.sleep(for: .seconds(2))      // daj systemowi czas na pokazanie banera
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("błąd powiadomienia: \(error)\n".utf8))
            exit(70)
        }
    }
    RunLoop.main.run()                                   // top-level bez await, więc wolno
}

// Zapis do potoku zamkniętego przez potomka (osascript) nie może zabić demona sygnałem SIGPIPE.
signal(SIGPIPE, SIG_IGN)

// Tryb GUI: pakiet `.app`, poza `--validate`. Ikona, okno i błędy pokazywane w GUI zamiast kończenia procesu.
let guiMode = Bundle.main.bundleURL.pathExtension == "app" && !validateOnly
if guiMode, SingleInstance.otherInstanceRunning(
    bundleID: Bundle.main.bundleIdentifier ?? "pl.automate.daemon", currentPID: getpid()) {
    // `deliverImmediately`: AppKit wstrzymuje rozproszone powiadomienia nieaktywnej aplikacji.
    DistributedNotificationCenter.default().postNotificationName(
        SingleInstance.showWindowNotification, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

/// Pusta konfiguracja w trybie GUI, gdy `config.yaml` nie istnieje (ręczne reguły są opcjonalne).
let emptyConfigText = "rules: []"
let triggersURL = path.deletingLastPathComponent().appendingPathComponent("triggers.yaml")
let triggerStore = TriggerFileStore(url: triggersURL)
let configURL: URL = path

@Sendable func readConfig() -> FileRead {
    if guiMode, !FileManager.default.fileExists(atPath: configURL.path) { return FileRead(text: emptyConfigText) }
    if let problem = ConfigFileSafety.problem(atPath: configURL.path) {
        return FileRead(error: "odmowa wczytania: \(problem)")
    }
    guard let text = try? String(contentsOf: configURL, encoding: .utf8) else {
        return FileRead(error: "nie można odczytać \(configURL.path)")
    }
    return FileRead(text: text)
}

/// Usunięty plik to pusta lista; plik niebezpieczny lub nieczytelny traktowany jest jak zepsuty.
@Sendable func readTriggers() -> FileRead {
    do {
        return FileRead(text: try triggerStore.loadText() ?? "")
    } catch {
        return FileRead(error: String(describing: error))
    }
}

var startupReport = LoadReport()
let startupConfig: String
if guiMode {
    // Katalog ma istnieć: obserwatorzy plików zakładają się na nim od razu.
    try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let read = readConfig()
    startupConfig = read.text ?? emptyConfigText
    startupReport.configError = read.error
} else {
    do {
        if let problem = ConfigFileSafety.problem(atPath: path.path) {
            FileHandle.standardError.write(Data("odmowa wczytania \(path.path): \(problem)\n".utf8))
            exit(65)
        }
        startupConfig = try String(contentsOf: path, encoding: .utf8)
        let configuration = try Configuration.parse(yaml: startupConfig)
        print("konfiguracja OK: \(configuration.rules.count) reguł, \(configuration.matchers.count) dopasowań kalendarza, "
            + "\(configuration.demandedKeys.count) żądanych kluczy")
    } catch let error as RuleParseError {
        FileHandle.standardError.write(Data("błąd konfiguracji (\(path.path)): \(error)\n".utf8))
        exit(65)
    } catch {
        FileHandle.standardError.write(Data("nie można wczytać \(path.path): \(error.localizedDescription)\n".utf8))
        exit(66)
    }
}

// Plik wyzwalaczy leży obok konfiguracji i może nie istnieć. Poza `--validate` zepsuty plik nie
// zatrzymuje demona: startuje bez wyzwalaczy, a poprawka wejdzie przeładowaniem.
var initialTriggers: String?
var parsedTriggers: [Trigger] = []
do {
    let text = try triggerStore.loadText()
    parsedTriggers = try text.map { try TriggerFile.parse(yaml: $0) } ?? []
    initialTriggers = text
    print(text == nil ? "wyzwalacze OK: brak pliku \(triggersURL.path)" : "wyzwalacze OK: \(parsedTriggers.count)")
} catch {
    try? FileHandle.standardError.write(contentsOf: Data("błąd wyzwalaczy (\(triggersURL.path)): \(error)\n".utf8))
    if validateOnly { exit(65) }
    startupReport.triggersError = String(describing: error)
}
if validateOnly { exit(0) }

/// Jeden demon na katalog danych, także między trybem CLI a aplikacją: dwa procesy uruchamiałyby te same wyzwalacze i reguły
/// plikowe na tych samych folderach (podwójne akcje, wyścig przeniesień) i pisały do jednej bazy historii. Blokada `flock` znika
/// sama z końcem procesu, także po awarii.
let instanceLock: Int32 = {
    let url = path.deletingLastPathComponent().appendingPathComponent("daemon.lock")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(url.path, O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else {
        let reason = String(cString: strerror(errno))
        FileHandle.standardError.write(Data("nie można utworzyć blokady \(url.path): \(reason)\n".utf8))
        exit(73)                                                  // EX_CANTCREAT, a nie „inny demon”
    }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        FileHandle.standardError.write(Data("inny proces autoMate już działa na \(url.deletingLastPathComponent().path); kończę\n".utf8))
        exit(75)
    }
    return descriptor
}()
_ = instanceLock

/// Zadanie launchd (start przy logowaniu), a nie uruchomienie przez użytkownika.
let launchedByAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "pl.automate.daemon"
// Pod launchd stderr idzie do logu sam; przy `open` trafia w próżnię, więc GUI dopisuje wprost.
let logFile: DiagnosticLogFile? = guiMode && !launchedByAgent ? DiagnosticLogFile(url: DefaultPaths.log) : nil

/// Co ile wierszy sprawdzać rozmiar logu (przycięcie jest tanie, ale `fstat` przy każdej linii jest zbędny).
final class LogLineCounter: @unchecked Sendable {
    static let checkEvery = 500
    private let lock = NSLock()
    private var count = 0
    func next() -> Bool { lock.withLock { count += 1; return count % Self.checkEvery == 1 } }
}
let logLines = LogLineCounter()

/// Przycięcie i zapis pod jedną blokadą: linia dopisana między odczytem końcówki a przycięciem przepadłaby albo nadpisała
/// początek pliku.
let logWriteLock = NSLock()

@Sendable func writeLog(_ line: String) {
    logWriteLock.lock(); defer { logWriteLock.unlock() }
    if logLines.next() { DiagnosticLogFile.trimIfNeeded(DefaultPaths.log) }   // także plik stderr pod launchd
    let stamp = ISO8601DateFormatter().string(from: Date())
    let text = "\(stamp) \(line)"
    logFile?.append(text)
    // `write(contentsOf:)` rzuca błąd, a `write(_:)` przy zamkniętym stderr kończy proces wyjątkiem ObjC.
    try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8))
}

/// Czy log diagnostyczny jest włączony; ustawienia w GUI zmieniają to w locie.
final class VerboseFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool
    init(_ enabled: Bool) { self.enabled = enabled }
    var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }
}

// `state.json` leży obok konfiguracji, jak `triggers.yaml`, więc `--config` nie dotyka stanu domyślnego.
let stateStore = AppStateStore(url: path.deletingLastPathComponent().appendingPathComponent("state.json"))
let appState = guiMode ? stateStore.load() : AppState()
let verboseFlag = VerboseFlag(verbose || appState.verbose)
// W GUI log można włączyć w trakcie pracy, więc domknięcie jest zawsze, a o wypisaniu decyduje flaga.
@Sendable func writeLogIfEnabled(_ line: String) {
    if verboseFlag.isEnabled { writeLog(line) }
}
let log: (@Sendable (String) -> Void)? = (guiMode || verbose) ? writeLogIfEnabled : nil
// Jeden dziennik na cały proces: ostatnie uruchomienia przeżywają przeładowanie i wstrzymanie.
let runLog = RunLog(initial: appState.lastRuns)
// Zmiany stanu w logu: przy wyłączonym logu nic nie subskrybuje demona ani nie formatuje zmian.
let changeLogger = StateChangeLogger(enabled: verboseFlag.isEnabled, write: writeLogIfEnabled)
let host = DaemonHost(
    prepare: { await changeLogger.attach($0) },       // przed startem: widać też stan początkowy
    factory: { Daemon.production(configuration: $0, triggers: $1, runLog: runLog, log: log) })
let startupTriggers = initialTriggers
let startupTriggerList = parsedTriggers

// Reguły plikowe: trzeci silnik obok ręcznych reguł i wyzwalaczy; własny plik, własna „ostatnia dobra wersja”.
let fileRulesURL = dataDirectory.appendingPathComponent("file-rules.yaml")
let fileRuleStore = FileRuleStore(url: fileRulesURL)

@Sendable func readFileRules() -> FileRead {
    do { return FileRead(text: try fileRuleStore.loadText()) } catch { return FileRead(error: String(describing: error)) }
}

let fileHistory: FileHistoryStore? = {
    try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    guard let history = try? FileHistoryStore(path: dataDirectory.appendingPathComponent("file-history.sqlite").path) else {
        writeLog("reguły plikowe wyłączone: nie można otworzyć dziennika")
        return nil
    }
    return history
}()

/// Retencja bazy dziennika: przy starcie i potem raz na dobę (jeden sen na dobę, bez odpytywania). Błąd tylko trafia do logu.
let historyRetentionTask: Task<Void, Never>? = fileHistory.map { history in
    Task.detached(priority: .background) {
        while !Task.isCancelled {
            do {
                let report = try history.applyRetention()
                if report.totalDeleted > 0 {
                    writeLog("dziennik: usunięto \(report.historyDeleted) wpisów, \(report.pathsDeleted) ścieżek, \(report.matchesDeleted) dat dopasowań\(report.compacted ? " (plik skompaktowany)" : "")")
                }
            } catch {
                writeLog("dziennik: czyszczenie nie powiodło się: \(error)")
            }
            try? await Task.sleep(for: .seconds(86_400))
        }
    }
}

let fileRuleHost: FileRuleHost? = fileHistory.map { history in
    FileRuleHost(
        read: readFileRules,
        makeEngine: { folders in
            FileRuleEngine(
                folders: folders, processor: FileRuleProcessor(history: history), history: history,
                watcher: SystemFolderWatcher(mode: .fileRules), environment: SystemTimeEnvironment(),
                onResult: { event in
                    let rules = event.result.matched.map(\.ruleName).joined(separator: ", ")
                    writeLogIfEnabled("pliki: \(event.result.originalPath) → \(rules)\(event.dryRun ? " (podgląd)" : "")\(event.result.failed ? " [błąd]" : "")")
                })
        },
        identities: VolumeIdentityStore(url: dataDirectory.appendingPathComponent("volume-identities.json")))
}

/// Jedno API reguł plikowych dla GUI (plik, silnik, dziennik, cofanie).
let fileRuleManager: FileRuleManager? = {
    guard let fileRuleHost, let fileHistory else { return nil }
    return FileRuleManager(store: fileRuleStore, host: fileRuleHost, history: fileHistory)
}()

let controller: AppController? = guiMode ? makeController() : nil

@MainActor func makeController() -> AppController {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    return AppController(
        host: host, runLog: runLog, stateStore: stateStore, triggerStore: triggerStore,
        loginItem: LoginItem(
            plistURL: DefaultPaths.launchAgent,
            executablePath: DefaultPaths.loginExecutable(running: Bundle.main.executablePath),
            logPath: DefaultPaths.log.path),
        catalog: LiveSystemCatalog(), initialTriggers: startupTriggerList, initialState: appState,
        configURL: configURL, triggersURL: triggersURL, logURL: DefaultPaths.log,
        notifier: UserNotificationPoster.isAvailable ? UserNotificationPoster() : nil,
        fileRules: fileRuleManager,
        onVerbose: { enabled in
            verboseFlag.isEnabled = enabled
            Task { await changeLogger.setEnabled(enabled) }
        })
}

/// Ten sam błąd zepsutego pliku trafia do logu raz, a nie przy każdym zdarzeniu obserwatora.
let rejectionFilter = ChangedMessageFilter()

/// Przeładowanie: błędny lub niebezpieczny plik nie zatrzymuje działających automatyzacji z obu plików.
/// Pliki czyta host w swojej kolejce, więc spóźniony odczyt nie cofnie nowszego zapisu z GUI.
@Sendable func performReload(config: Bool, triggers: Bool, reason: String) async {
    let report = await host.reload(reading: {
        (config: config ? readConfig() : nil, triggers: triggers ? readTriggers() : nil)
    })
    if let error = report.configError {
        if rejectionFilter.shouldLog(error, for: "config") {
            writeLog("przeładowanie konfiguracji odrzucone (\(reason)), działa poprzednia wersja: \(error)")
        }
    } else if config {
        _ = rejectionFilter.shouldLog(nil, for: "config")
        log?("konfiguracja sprawdzona (\(reason))")
    }
    if let error = report.triggersError {
        if rejectionFilter.shouldLog(error, for: "triggers") {
            writeLog("przeładowanie wyzwalaczy odrzucone (\(reason)), działa poprzednia wersja: \(error)")
        }
    } else if triggers {
        _ = rejectionFilter.shouldLog(nil, for: "triggers")
        log?("wyzwalacze sprawdzone (\(reason))")
    }
    await controller?.didReload(report, checkedConfig: config, checkedTriggers: triggers)
}

@Sendable func reload(config: Bool, triggers: Bool, reason: String) {
    Task { await performReload(config: config, triggers: triggers, reason: reason) }
}

let firstReport = startupReport
// Start w Task, bo pętli zdarzeń nie wolno uruchamiać z kontekstu asynchronicznego (top-level await).
Task {
    await controller?.observeRuns()
    await host.setPaused(appState.paused)             // przed startem: wstrzymany demon nie rusza źródeł
    if let fileRuleManager { await fileRuleManager.setAppPaused(appState.paused) } else { await fileRuleHost?.setPaused(appState.paused) }
    await fileRuleHost?.start()
    var report = await host.start(config: startupConfig, triggers: startupTriggers)
    report.configError = firstReport.configError ?? report.configError
    report.triggersError = firstReport.triggersError ?? report.triggersError
    if let error = report.configError, rejectionFilter.shouldLog(error, for: "config") {
        writeLog("błąd konfiguracji: \(error)")
    }
    if let error = report.triggersError, rejectionFilter.shouldLog(error, for: "triggers") {
        writeLog("błąd wyzwalaczy: \(error)")
    }
    controller?.setStatus(report)
    log?(appState.paused ? "demon wstrzymany" : "demon wystartował")
}

// Wybudzenie: źródła mogły przegapić zmiany podczas snu.
let wake = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
) { _ in Task { await host.resync(); await fileRuleHost?.wake() } }
_ = wake

// Dyski: podłączenie i odłączenie rozstrzyga foldery na woluminach od nowa (obcy dysk pod znaną nazwą nigdy nie dostaje reguł).
let volumeObservers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
    NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
        VolumeIdentifier.forgetMountedDevices()
        Task { await fileRuleHost?.volumesChanged() }
    }
}
_ = volumeObservers

// SIGHUP i zmiana pliku (z debounce) przeładowują konfigurację i wyzwalacze. Plik może nie istnieć, a
// ponawianie otwarcia byłoby pollingiem, więc obserwowany jest też katalog.
let configWatcher = SiblingFileWatcher(path: configURL.path) {
    reload(config: true, triggers: false, reason: "zmiana pliku")
}
let triggersWatcher = SiblingFileWatcher(path: triggersURL.path) {
    reload(config: false, triggers: true, reason: "zmiana pliku wyzwalaczy")
}
let fileRulesWatcher = SiblingFileWatcher(path: fileRulesURL.path) {
    Task { await fileRuleHost?.reload() }
}

signal(SIGHUP, SIG_IGN)
let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
hup.setEventHandler {
    configWatcher.rearm()
    triggersWatcher.rearm()
    fileRulesWatcher.rearm()
    reload(config: true, triggers: true, reason: "SIGHUP")
    Task { await fileRuleHost?.reload() }
}
hup.resume()

// Zakończenie: SIGTERM (launchd), SIGINT (Ctrl-C) i „Zakończ” w menu zatrzymują źródła przed wyjściem.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    var isStarted: Bool { lock.withLock { started } }
    /// `true` tylko przy pierwszym wywołaniu.
    func begin() -> Bool { lock.withLock { defer { started = true }; return !started } }
}
let stopping = StopFlag()

@Sendable func stopAndExit() {
    // Drugi sygnał (lub zawieszone zatrzymanie) kończy proces od razu; `exit` nie może biec z dwóch wątków.
    guard stopping.begin() else { _exit(130) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { _exit(130) }
    Task {
        await fileRuleHost?.stop()
        await host.stop()
        // `exit` na głównym wątku: destruktory statyczne nie mogą biec równolegle z pętlą AppKit.
        await MainActor.run { exit(0) }
    }
}

// Skróty (App Intents): intencje w pliku Intents.swift czytają stan działającej aplikacji przez ten most.
IntentBridge.shared.query = { keys in await host.query(keys) }
IntentBridge.shared.files = fileRuleManager.map { FileIntentService(manager: $0) }
IntentBridge.shared.choices = SystemCatalogChoices(catalog: LiveSystemCatalog())
IntentBridge.shared.isPaused = { await MainActor.run { controller?.isPaused ?? false } }
IntentBridge.shared.setPaused = { paused in await MainActor.run { controller?.setPaused(paused) } }
IntentBridge.shared.triggers = { await host.triggers().map { .init(id: $0.id, name: $0.name, enabled: $0.enabled) } }
IntentBridge.shared.runTrigger = { id in
    guard let trigger = await host.triggers().first(where: { $0.id == id }), let event = trigger.events.sorted(by: { "\($0)" < "\($1)" }).first else { return false }
    await host.runNow(id, event: event, detail: nil)
    return true
}

var signalSources: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { stopAndExit() }
    source.resume()
    signalSources.append(source)
}

if let controller {
    controller.reloadAfterSave = {
        await performReload(config: false, triggers: true, reason: "zapis z GUI")
    }
    controller.onPausedChanged = { paused in
        if let fileRuleManager { await fileRuleManager.setAppPaused(paused) } else { await fileRuleHost?.setPaused(paused) }
    }
    controller.onQuit = {
        // Powtórne „Zakończ” (także `terminate` systemu) nie jest już sygnałem awaryjnym.
        if !stopping.isStarted { stopAndExit() }
    }
    NSApp.delegate = controller
    let showObserver = DistributedNotificationCenter.default().addObserver(
        forName: SingleInstance.showWindowNotification, object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { controller.showWindow() } }
    _ = showObserver
    // Aktualizacje (Sparkle): tylko w pakiecie .app z kluczem aktualizacji; bez niego model zostaje „niedostępny”.
    AppUpdater.shared.start(
        notifier: UserNotificationPoster.isAvailable ? UserNotificationPoster() : nil,
        log: { message in log?(message) })
    // Uruchomienie przez użytkownika pokazuje okno; start przy logowaniu (zadanie launchd) działa w tle.
    if !launchedByAgent { controller.showWindow() }
    NSApp.run()
} else {
    RunLoop.main.run()
}
