import Foundation
import os
import AutoMateCore
import AutoMateRules
import AutoMateSources
import AutoMateActions
import AutoMateTriggers

/// Składa całość: `StateStore` + `SourceRegistry` (źródła) + `RuleEngine` (reguły z `config.yaml`) +
/// `TriggerEngine` (wyzwalacze z `triggers.yaml`) + wykonawca akcji.
///
/// Źródła są rejestrowane zawsze, ale startują leniwie: tylko te, których klucze żądają reguły albo
/// włączone wyzwalacze (dzierżawy obu silników na wspólnym rejestrze). Zwolnienie dzierżaw przy
/// `stop()` zatrzymuje je z powrotem.
public actor Daemon {
    private let store: StateStore
    private let registry: SourceRegistry
    private let engine: RuleEngine
    private let makeTriggerEngine: @Sendable ([Trigger]) -> TriggerEngine
    private var triggerEngine: TriggerEngine
    private let sources: [any EventSource]
    private var registered = false
    private var running = false

    public init(
        configuration: Configuration, triggers: [Trigger] = [], sources: [any EventSource],
        runner: any ActionRunning & ActionExecuting, runLog: RunLog = RunLog(),
        store: StateStore = StateStore(), isLocked: @escaping @Sendable () -> Bool = { false }
    ) {
        let registry = SourceRegistry(store: store)
        self.store = store
        self.sources = sources
        self.registry = registry
        self.engine = RuleEngine(rules: configuration.rules, store: store, registry: registry, runner: runner)
        let makeTriggerEngine: @Sendable ([Trigger]) -> TriggerEngine = { triggers in
            TriggerEngine(
                triggers: triggers, store: store, registry: registry, executor: runner, runLog: runLog,
                isLocked: isLocked)
        }
        self.makeTriggerEngine = makeTriggerEngine
        self.triggerEngine = makeTriggerEngine(triggers)
    }

    /// Produkcyjne złożenie: VPN (SystemConfiguration), zasilanie (IOKit), aplikacje (NSWorkspace), Bluetooth (IOBluetooth), okno (Accessibility), kalendarz (EventKit), czas, blokada ekranu, wygląd, klapa, monitory, uśpienie i sesja, akcje przez procesy systemowe.
    public static func production(
        configuration: Configuration, triggers: [Trigger], runLog: RunLog, log: (@Sendable (String) -> Void)? = nil
    ) -> Daemon {
        let notifier: (any NotificationPosting)? = UserNotificationPoster.isAvailable ? UserNotificationPoster() : nil
        log?(notifier == nil ? "powiadomienia: osascript (uruchom z pakietu .app, by użyć UserNotifications)" : "powiadomienia: UserNotifications")
        let onFailure = failureHandler(log: log)
        return Daemon(
            configuration: configuration,
            triggers: triggers,
            sources: [
                VPNSource(provider: SystemVPNProvider()),
                PowerSource(provider: SystemPowerProvider()),
                AppSource(provider: SystemAppProvider()),
                BluetoothSource(provider: SystemBluetoothProvider()),
                WindowSource(provider: SystemWindowProvider()),
                SystemStateSource(id: "screen", keys: [SystemStateKeys.screenLocked], debounce: .zero, provider: SystemScreenLockProvider()),
                SystemStateSource(id: "appearance", keys: [SystemStateKeys.appearanceMode], debounce: .milliseconds(200), provider: SystemAppearanceProvider()),
                SystemStateSource(id: "lid", keys: [SystemStateKeys.lidClosed], debounce: .milliseconds(200), provider: SystemLidProvider()),
                SystemStateSource(id: "monitor", keys: [SystemStateKeys.monitors], debounce: .milliseconds(800), provider: SystemMonitorProvider()),
                SystemStateSource(id: "sleep", keys: [SystemStateKeys.sleepCount, SystemStateKeys.wakeCount], debounce: .zero, provider: SystemSleepProvider()),
                SystemStateSource(id: "session", keys: [SystemStateKeys.loginCount, SystemStateKeys.logoutCount], debounce: .zero, provider: SystemSessionProvider()),
                TimeSource(schedules: Dictionary(uniqueKeysWithValues: triggers.compactMap(\.timeEntry).map { ($0.name, $0.schedule) }),
                           environment: SystemTimeEnvironment()),
                SystemStateSource(id: "wifi", keys: [SystemStateKeys.wifiSSID], debounce: .milliseconds(500), provider: SystemWiFiProvider()),
                SystemStateSource(id: "lan", keys: [SystemStateKeys.lanConnected], debounce: .milliseconds(500), provider: SystemLANProvider()),
                SystemStateSource(id: "focus", keys: [SystemStateKeys.focusActive], debounce: .zero, provider: SystemFocusProvider()),
                SystemStateSource(id: "usb", keys: [SystemStateKeys.usbDevices], debounce: .milliseconds(500), provider: SystemUSBProvider()),
                SystemStateSource(id: "volume", keys: [SystemStateKeys.volumes], debounce: .milliseconds(500), provider: SystemVolumeProvider()),
                SystemStateSource(id: "camera", keys: [SystemStateKeys.camerasRunning], debounce: .milliseconds(200), provider: SystemCameraProvider()),
                SystemStateSource(id: "audio", keys: [SystemStateKeys.audioPlaying, SystemStateKeys.audioRecording, SystemStateKeys.audioOutput], debounce: .milliseconds(200), provider: SystemAudioProvider()),
                sunSource(triggers: triggers),
                SystemStateSource(id: "music", keys: [SystemStateKeys.musicTrack], debounce: .milliseconds(300), provider: SystemMusicProvider()),
                SystemStateSource(
                    id: "activity",
                    keys: [SystemStateKeys.awayCount, SystemStateKeys.returnCount, SystemStateKeys.spaceCount,
                           SystemStateKeys.screensSleepCount, SystemStateKeys.screensWakeCount],
                    debounce: .zero, provider: SystemActivityProvider()),
                SystemStateSource(
                    id: "net",
                    keys: [SystemStateKeys.netInternet, SystemStateKeys.netWiFi, SystemStateKeys.netEthernet,
                           SystemStateKeys.netCellular, SystemStateKeys.netLoopback],
                    debounce: .milliseconds(500), provider: SystemNetworkProvider()),
                SystemStateSource(
                    id: "system", keys: [SystemStateKeys.thermalLevel, SystemStateKeys.memoryPressure],
                    debounce: .zero, provider: SystemPressureProvider()),
                IntermezzoAdaptiveSource(publisher: SystemIntermezzoPublisher(), legacy: IntermezzoSource(probe: SystemIntermezzoProbe())),
                SystemStateSource(id: "engf", keys: EngfKeys.all, debounce: .zero, provider: SystemEngfProvider()),
                MessagesSource(provider: SystemMessagesProvider(), watcher: SystemFolderWatcher(reportsFiles: false)),
                ClipboardSource(provider: SystemClipboardProvider(), readsText: triggers.contains(where: \.readsClipboardText)),
                ReminderSource(provider: EventKitReminderProvider(), matches: triggers.compactMap(\.reminderMatch)),
                BLENearbySource(
                    matches: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, BLENearbyMatch)? in
                        guard case .bleNearby(let match) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, match)
                    }),
                    scanner: SystemBLEScanner()),
                FileContentSource(
                    rules: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, FileContentRule)? in
                        guard case .fileContent(let path, let pattern) = t.kind, let name = t.staticSourceName else { return nil }
                        // Przy „jest równy” pomijamy białe znaki na brzegach: pliki zwykle kończą się nową linią.
                        let trims = pattern.mode == .equals
                        return (name, FileContentRule(path: path, matches: {
                            pattern.matches(trims ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : $0)
                        }))
                    }),
                    watcher: SystemFolderWatcher()),
                PlaceSource(
                    regions: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, PlaceRegion)? in
                        guard case .place(let region) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, region)
                    }),
                    provider: SystemPlaceMonitor(), gate: locationGate(key: "places")),
                SystemStateSource(
                    id: "resource", keys: [SystemResourceProvider.memoryKey, SystemResourceProvider.diskKey],
                    debounce: .zero, provider: SystemResourceProvider()),
                MouseSource(
                    matches: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, MouseMatch)? in
                        guard case .mouse(let match) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, match)
                    }),
                    provider: SystemMouseProvider()),
                IdleSource(
                    thresholds: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, Duration)? in
                        guard case .idle(let threshold) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, threshold)
                    }),
                    provider: SystemIdleProvider(), environment: SystemTimeEnvironment()),
                HotkeySource(
                    hotkeys: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, HotKey)? in
                        guard case .hotkey(let key) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, key)
                    }),
                    provider: SystemHotkeyProvider()),
                FolderSource(
                    folders: Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, String)? in
                        guard case .folder(let path) = t.kind, let name = t.staticSourceName else { return nil }
                        return (name, path)
                    }),
                    watcher: SystemFolderWatcher()),
                calendarSource(configuration: configuration, triggers: triggers) { matchers, filter in
                    CalendarSource(provider: EventKitCalendarProvider(), matchers: matchers, filter: filter)
                },
            ],
            runner: actionRunner(base: ActionBridge(notifier: notifier, onFailure: onFailure), log: log, onFailure: onFailure),
            runLog: runLog,
            isLocked: ScreenLockState.isLocked)
    }

    /// Wschód i zachód słońca: terminy z ostatniej znanej lokalizacji (pamiętanej między uruchomieniami). Bez zgody na
    /// lokalizację źródło zgłasza odmowę, a po jej zmianie rejestr ponawia start.
    static func sunSource(triggers: [Trigger]) -> TimeSource {
        let location = LocationService.shared
        let schedules: [String: any MomentSchedule] = Dictionary(uniqueKeysWithValues: triggers.compactMap { t -> (String, any MomentSchedule)? in
            guard case .sun(let spec) = t.kind, let name = t.staticSourceName else { return nil }
            return (name, SunMoments(event: spec.event, offsetMinutes: spec.offsetMinutes, location: location.box))
        })
        return TimeSource(
            id: "sun", schedules: schedules, environment: SystemSunEnvironment(location: location),
            requires: [.location], gate: locationGate(key: "sun"))
    }

    /// Zgoda na lokalizację dla słońca i miejsc: bez zgody odmowa, przy nieustalonej status „czeka” i ponowienie startu
    /// po odpowiedzi użytkownika.
    static func locationGate(key: String) -> @Sendable (@escaping @Sendable () -> Void) throws -> Void { { retry in
        let location = LocationService.shared
        switch location.authorization {
        case .granted: location.ensureStarted()
        case .denied: throw SourceError.denied(.location)
        case .undetermined:
            location.ensureStarted()
            location.onceOnAuthorizationChange(key: key, retry)
            throw SourceError.unavailable(L("oczekiwanie na zgodę na lokalizację"))
        }
    } }

    /// Źródło kalendarza liczy dopasowania z `config.yaml` i te skompilowane z wyzwalaczy.
    static func calendarSource(
        configuration: Configuration, triggers: [Trigger],
        make: ([CalendarMatcher], CalendarFilter) -> any EventSource
    ) -> any EventSource {
        make(configuration.matchers + triggers.compactMap(\.calendarMatcher), configuration.calendarFilter)
    }

    /// Kolejność dekoratorów: log `--verbose` obejmuje też komunikat o porażce wykonania.
    static func actionRunner(
        base: any ActionRunning & ActionExecuting, log: (@Sendable (String) -> Void)?,
        onFailure: @escaping @Sendable (ActionFailure) -> Void
    ) -> any ActionRunning & ActionExecuting {
        let reporting = FailureReportingRunner(base: base, onFailure: onFailure)
        return log.map { LoggingRunner(base: reporting, write: $0) } ?? reporting
    }

    private static let logger = Logger(subsystem: "pl.automate", category: "actions")

    /// Porażki akcji idą zawsze do dziennika systemowego (inaczej demon z LaunchAgenta, bez `--verbose`,
    /// gubiłby je bez śladu), a przy `--verbose` także na stderr.
    static func failureHandler(
        log: (@Sendable (String) -> Void)?,
        system: @escaping @Sendable (String) -> Void = { message in
            Daemon.logger.error("\(message, privacy: .public)")
        }
    ) -> @Sendable (ActionFailure) -> Void {
        { failure in
            let message = "BŁĄD akcji [\(failure.rule)]: \(failure.reason)"
            system(message)
            log?(message)
        }
    }

    /// Strumień zmian stanu (diagnostyka, `--verbose`); kończy się przy `stop()`.
    public func changes() async -> AsyncStream<StateChange> { await store.changes() }

    public func start() async {
        if !registered {
            registered = true
            for source in sources { await registry.register(source) }
        }
        await engine.start()
        await triggerEngine.start()
        running = true
    }

    /// Wstrzymanie i zakończenie: przerywa także trwające akcje wyzwalaczy, razem z przejętymi od poprzednika.
    public func stop() async {
        running = false
        await engine.stop()
        await triggerEngine.stop()
        await finishStopping()
    }

    /// Pełna wymiana demona przy przeładowaniu: trwający skrót wyzwalacza dokończy pracę (zapis w GUI nie może go
    /// zabić), ale wychodzi stąd do następcy (`adoptRuns`), bo stary demon po wymianie jest już nieosiągalny.
    public func stopHandingOverRuns() async -> TriggerEngine.InFlightRuns {
        running = false
        await engine.stop()
        let runs = await triggerEngine.stopHandingOverRuns()
        await finishStopping()
        return runs
    }

    /// Wołane przed `start`, na następcy z `stopHandingOverRuns`.
    public func adoptRuns(_ runs: TriggerEngine.InFlightRuns) async {
        await triggerEngine.adopt(runs)
    }

    private func finishStopping() async {
        await registry.shutdown()
        // Po zatrzymaniu nic już nie przyjdzie, a konsument logu nie może zostać zawieszony na zawsze.
        await store.finishChanges()
    }

    /// Wymienia sam silnik wyzwalaczy; silnik reguł (jego stan, dzierżawa, trwające akcje) i źródła
    /// żądane przez oba silniki zostają nietknięte. Kolejność: stary silnik staje, oddając dzierżawę i trwające
    /// akcje (te nie są przerywane), a nowy przejmuje je jednym uzgodnieniem. Żaden moment nie ma dwóch aktywnych silników (zdarzenie
    /// nie odpali dwa razy) ani braku dzierżawy (źródło się nie zrestartuje). Zmiana stanu w tej przerwie
    /// wchodzi do bazy nowego silnika, więc nie odpala. Wywołujący szereguje to ze `start`/`stop`
    /// (`DaemonHost`). Nie zmienia dopasowań `CalendarSource`: to wymaga pełnej wymiany demona.
    public func replaceTriggers(_ triggers: [Trigger]) async {
        let previous = triggerEngine
        let replacement = makeTriggerEngine(triggers)
        triggerEngine = replacement
        guard running else { return }
        await replacement.start(adopting: await previous.stopHandingOverLease())
    }

    /// „Uruchom teraz”: działa też na demonie niewystartowanym (silnik wyzwalaczy tego nie wymaga).
    public func runNow(_ triggerID: UUID, event: TriggerEvent, detail: String?) async {
        await triggerEngine.runNow(triggerID, event: event, detail: detail)
    }

    /// Jednorazowy odczyt stanu dla Skrótów (App Intents): na czas odczytu bierze dzierżawę na klucze (źródło startuje, jeśli nie działało),
    /// czeka, aż wszystkie klucze się pojawią albo minie `timeout`, i zwalnia dzierżawę. Brakujące klucze nie wracają w wyniku.
    public func query(_ keys: Set<String>, timeout: TimeInterval = 4) async -> [String: StateValue] {
        let wanted = Set(keys.map { StateKey($0) })
        let lease = await registry.retain(wanted)
        defer { Task { await registry.release(lease) } }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let snapshot = await store.snapshot()
            let present = wanted.filter { snapshot[$0] != nil }
            if present.count == wanted.count || Date() >= deadline || Task.isCancelled {
                return Dictionary(uniqueKeysWithValues: present.compactMap { key in snapshot[key].map { (key.raw, $0) } })
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Ponawia start źródeł żądanych, a niedziałających (np. po przyznaniu zgody).
    public func retryFailedSources() async {
        await registry.retryFailed()
    }

    /// Bieżące statusy źródeł i strumień partii zmian; subskrypcję kończy anulowanie konsumenta.
    func sourceStatusFeed() async -> (statuses: [String: String], batches: AsyncStream<[StateChange]>) {
        let (snapshot, batches) = await store.subscribe()
        var statuses: [String: String] = [:]
        for (key, value) in snapshot { Self.applyStatus(key: key, value: value, to: &statuses) }
        return (statuses, batches)
    }

    /// Zapisuje wartość `source.<id>.status`; inne klucze pomija.
    static func applyStatus(key: StateKey, value: StateValue?, to statuses: inout [String: String]) {
        let parts = key.raw.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0] == "source", parts[1].hasSuffix(".status") else { return }
        let id = String(parts[1].dropLast(".status".count))
        if case .string(let text)? = value {
            statuses[id] = text
        } else {
            statuses[id] = nil
        }
    }

    /// Wołane po wybudzeniu z uśpienia: źródła mogły przegapić zmiany, więc odczytują stan ponownie.
    public func resync() async {
        await registry.resync()
    }
}
