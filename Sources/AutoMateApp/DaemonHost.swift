import AutoMateCore
import Foundation
import AutoMateRules
import AutoMateSources
import AutoMateTriggers

/// Wynik wczytania plików; `nil` oznacza, że dany plik jest w porządku albo nie był zmieniany.
public struct LoadReport: Sendable, Equatable {
    public var configError: String?
    public var triggersError: String?

    public init(configError: String? = nil, triggersError: String? = nil) {
        self.configError = configError
        self.triggersError = triggersError
    }
}

/// Wynik odczytu pliku do przeładowania: tekst albo powód, dla którego zostaje poprzednia wersja.
public struct FileRead: Sendable, Equatable {
    public var text: String?
    public var error: String?

    public init(text: String? = nil, error: String? = nil) {
        self.text = text
        self.error = error
    }
}

/// Trzyma działającego `Daemon` i wymienia go przy zmianie `config.yaml` lub `triggers.yaml`.
///
/// Każdy plik ma własną „ostatnią dobrą wersję”, więc zepsuty plik nigdy nie zatrzymuje automatyzacji
/// z drugiego: błąd przy starcie daje dla tego pliku pustą zawartość, a przy przeładowaniu zostawia
/// poprzednią. Nowy tekst jest najpierw parsowany; potem następuje pełna wymiana demona albo, gdy zmieniły
/// się same wyzwalacze, wymiana tylko ich silnika (zob. `reloadNow`).
///
/// Wstrzymanie zatrzymuje demona, a kolejne przeładowania tylko zapamiętują treść; wznowienie
/// uruchamia demona z bieżących dobrych wersji. Po `stop()` nic już demona nie uruchomi (poza `start`).
/// Wszystkie operacje idą jednym łańcuchem (actor jest reentrant na `await`), więc się nie przeplatają.
public actor DaemonHost {
    private let factory: @Sendable (Configuration, [Trigger]) -> Daemon
    private let prepare: (@Sendable (Daemon) async -> Void)?
    private var current: Daemon?
    private var configuration = Configuration.empty
    private var configText: String?
    private var triggerList: [Trigger] = []
    private var triggersText: String?
    private var started = false
    private var paused = false
    private var tail: Task<Void, Never>?
    private var statusFeed: (id: UUID, output: AsyncStream<[String: String]>.Continuation)?
    private var statusConsumer: Task<Void, Never>?

    /// `prepare` wołane na każdym nowym demonie tuż przed jego startem (np. subskrypcja logu zmian).
    /// `factory` dostaje bieżące dobre wersje obu plików; to, co ma przetrwać wymianę demona
    /// (np. `RunLog`), wywołujący tworzy raz i przechwytuje w domknięciu.
    public init(
        prepare: (@Sendable (Daemon) async -> Void)? = nil,
        factory: @escaping @Sendable (Configuration, [Trigger]) -> Daemon
    ) {
        self.prepare = prepare
        self.factory = factory
    }

    /// `triggers == nil` oznacza brak pliku wyzwalaczy (to nie jest błąd).
    public func start(config: String, triggers: String?) async -> LoadReport {
        await serialized { await self.startNow(config: config, triggers: triggers) }
    }

    /// `nil` = bez zmiany danego pliku. Plik usunięty przekazuje się jako pusty tekst.
    public func reload(config: String?, triggers: String?) async -> LoadReport {
        await serialized { await self.reloadNow(config: config, triggers: triggers) }
    }

    /// Przeładowanie z odczytem pliku **w kolejce operacji**. Odczyt wykonany przed wejściem do kolejki mógłby
    /// dojść do hosta po nowszym zapisie z GUI i na chwilę przywrócić starą treść. `nil` = pliku nie sprawdzamy.
    /// Błąd odczytu trafia do raportu i zostawia działającą wersję.
    public func reload(
        reading read: @escaping @Sendable () -> (config: FileRead?, triggers: FileRead?)
    ) async -> LoadReport {
        await serialized {
            let files = read()
            var report = await self.reloadNow(config: files.config?.text, triggers: files.triggers?.text)
            report.configError = files.config?.error ?? report.configError
            report.triggersError = files.triggers?.error ?? report.triggersError
            return report
        }
    }

    public func setPaused(_ paused: Bool) async {
        await serialized { await self.setPausedNow(paused) }
    }

    public func stop() async {
        await serialized { await self.stopNow() }
    }

    public func resync() async {
        await serialized { await self.current?.resync() }
    }

    /// Ponawia start źródeł żądanych, a niedziałających. Woła to GUI przy aktywacji aplikacji i otwarciu okna:
    /// zgoda przyznana w Ustawieniach działa bez restartu i bez odpytywania.
    public func retryFailedSources() async {
        await serialized { await self.current?.retryFailedSources() }
    }

    /// Statusy źródeł (`id` → `source.<id>.status`) dla otwartego okna. Działa przez wymiany demona; przy
    /// wstrzymaniu lista jest pusta. Subskrypcja trwa, dopóki konsument iteruje, a kolejne wywołanie zastępuje
    /// poprzednie, więc po zamknięciu okna nic nie obserwuje demona.
    public func sourceStatuses() async -> AsyncStream<[String: String]> {
        await serialized { await self.openStatusFeed() }
    }

    /// Odczyt stanu dla Skrótów; pusty, gdy demon jest wstrzymany albo niewystartowany.
    public func query(_ keys: Set<String>, timeout: TimeInterval = 4) async -> [String: StateValue] {
        let daemon = await serialized { await self.currentDaemon() }
        return await daemon?.query(keys, timeout: timeout) ?? [:]
    }

    /// Ostatnie poprawne wyzwalacze (także przy wstrzymaniu i po zatrzymaniu).
    public func triggers() -> [Trigger] { triggerList }

    /// Nazwy reguł z ostatniej poprawnej konfiguracji (GUI ich nie edytuje, pokazuje tylko licznik).
    public func ruleNames() -> [String] { configuration.rules.map(\.name) }

    /// „Uruchom teraz” z bieżących dobrych wersji plików. Przy wstrzymaniu wykonuje na niewystartowanym
    /// demonie: ten nie rejestruje źródeł ani dzierżaw, więc wstrzymanie pozostaje wstrzymaniem. Same akcje
    /// biegną poza łańcuchem operacji, żeby wolny skrót (do 30 s) nie blokował przeładowania ani pauzy.
    public func runNow(_ triggerID: UUID, event: TriggerEvent, detail: String?) async {
        let daemon = await serialized { await self.daemonForManualRun() }
        await daemon?.runNow(triggerID, event: event, detail: detail)
    }

    // MARK: -

    private func daemonForManualRun() -> Daemon? {
        guard started else { return nil }
        return current ?? factory(configuration, triggerList)
    }

    private func startNow(config: String, triggers: String?) async -> LoadReport {
        await shutDownCurrent()
        configuration = .empty
        configText = nil
        triggerList = []
        triggersText = nil
        var report = LoadReport()
        _ = accept(config: config, into: &report)
        // Brak pliku i pusty plik to ta sama (pusta) treść: późniejsze "" nie restartuje demona.
        _ = accept(triggers: triggers ?? "", into: &report)
        started = true
        await launchIfAllowed()
        return report
    }

    private func reloadNow(config: String?, triggers: String?) async -> LoadReport {
        guard started else { return LoadReport() }
        var report = LoadReport()
        let previousSources = Self.fixedSources(triggerList)
        let configChanged = config.map { accept(config: $0, into: &report) } ?? false
        let triggersChanged = triggers.map { accept(triggers: $0, into: &report) } ?? false
        // GUI zapisuje `triggers.yaml` często, a pełna wymiana restartuje reguły (ponowne `run_on_start`,
        // przerwane akcje, odliczanie `for:` od zera, zgubione `on_exit`). Dlatego same wyzwalacze wymienia
        // się w działającym demonie. Wyjątek: `CalendarSource`, `TimeSource`, `FolderSource` i `HotkeySource` mają stałe listy (dopasowania,
        // harmonogramy, foldery, skróty), więc ich zmiana wymaga pełnej wymiany.
        if configChanged || (triggersChanged && Self.fixedSources(triggerList) != previousSources) {
            let inFlight = await swapOutCurrent()
            await launchIfAllowed(adopting: inFlight)
        } else if triggersChanged {
            await current?.replaceTriggers(triggerList)
        }
        return report
    }

    /// Nazwy są unikalne (`t-<id>`); sortowanie sprawia, że sama zmiana kolejności w pliku nic nie znaczy.
    /// Źródła ze stałą listą (dopasowania kalendarza, harmonogramy czasu i słońca, foldery, skróty klawiszowe): ich zmiana wymaga pełnej wymiany demona.
    private struct FixedSources: Equatable {
        let matchers: [CalendarMatcher]
        let signatures: [String]
    }

    private static func fixedSources(_ triggers: [Trigger]) -> FixedSources {
        FixedSources(
            matchers: triggers.compactMap(\.calendarMatcher).sorted { $0.name < $1.name },
            signatures: triggers.compactMap(\.staticSourceSignature).sorted())
    }

    private func setPausedNow(_ paused: Bool) async {
        self.paused = paused
        if paused {
            await shutDownCurrent()
        } else if current == nil {
            await launchIfAllowed()
        }
    }

    private func stopNow() async {
        started = false
        await shutDownCurrent()
    }

    /// Zapamiętuje poprawny tekst; zwraca `true`, gdy treść faktycznie się zmieniła.
    private func accept(config text: String, into report: inout LoadReport) -> Bool {
        guard text != configText else { return false }
        do {
            configuration = try Configuration.parse(yaml: text)
            configText = text
            return true
        } catch {
            report.configError = String(describing: error)
            return false
        }
    }

    private func accept(triggers text: String, into report: inout LoadReport) -> Bool {
        guard text != triggersText else { return false }
        do {
            triggerList = try TriggerFile.parse(yaml: text)
            triggersText = text
            return true
        } catch {
            report.triggersError = String(describing: error)
            return false
        }
    }

    private func launchIfAllowed(adopting inFlight: TriggerEngine.InFlightRuns? = nil) async {
        guard started, !paused else {
            inFlight?.cancel()                            // nie ma następcy, który by za nie odpowiadał
            return
        }
        let daemon = factory(configuration, triggerList)
        if let inFlight { await daemon.adoptRuns(inFlight) }
        await prepare?(daemon)
        await feedStatuses(from: daemon)                  // przed startem: widać też statusy startowe
        await daemon.start()
        current = daemon
    }

    /// Jak `shutDownCurrent`, ale trwające akcje wyzwalaczy przechodzą do następcy.
    private func swapOutCurrent() async -> TriggerEngine.InFlightRuns? {
        statusConsumer?.cancel()
        statusConsumer = nil
        let inFlight = await current?.stopHandingOverRuns()
        if current != nil { statusFeed?.output.yield([:]) }
        current = nil
        return inFlight
    }

    private func shutDownCurrent() async {
        statusConsumer?.cancel()
        statusConsumer = nil
        await current?.stop()
        if current != nil { statusFeed?.output.yield([:]) }
        current = nil
    }

    // MARK: - Statusy źródeł

    private func openStatusFeed() async -> AsyncStream<[String: String]> {
        statusFeed?.output.finish()
        let id = UUID()
        let (stream, output) = AsyncStream<[String: String]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        output.onTermination = { [weak self] _ in
            Task { await self?.statusFeedEnded(id) }
        }
        statusFeed = (id, output)
        if let current {
            await feedStatuses(from: current)
        } else {
            output.yield([:])
        }
        return stream
    }

    private func statusFeedEnded(_ id: UUID) {
        guard statusFeed?.id == id else { return }
        statusFeed = nil
        statusConsumer?.cancel()
        statusConsumer = nil
    }

    private func feedStatuses(from daemon: Daemon) async {
        statusConsumer?.cancel()
        statusConsumer = nil
        guard let feed = statusFeed else { return }
        let (initial, batches) = await daemon.sourceStatusFeed()
        // Konsument mógł zniknąć w trakcie `await`; bez niego subskrypcja wisiałaby do końca demona.
        guard statusFeed?.id == feed.id else { return }
        feed.output.yield(initial)
        let output = feed.output
        statusConsumer = Task {
            var statuses = initial
            for await batch in batches {
                let before = statuses
                for change in batch { Daemon.applyStatus(key: change.key, value: change.new, to: &statuses) }
                if statuses != before { output.yield(statuses) }
            }
        }
    }

    private func currentDaemon() -> Daemon? { current }

    private func serialized<Result: Sendable>(_ work: @escaping @Sendable () async -> Result) async -> Result {
        let previous = tail
        let task = Task<Result, Never> {
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}
