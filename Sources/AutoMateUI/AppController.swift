import AutoMateCore
import AppKit
import AutoMateActions
import AutoMateApp
import AutoMateTriggers
import SwiftUI

/// Część GUI działającego demona: ikona w pasku menu, okno i zapis stanu aplikacji.
/// Okno trzyma widoki tylko wtedy, gdy jest otwarte: zamknięcie zdejmuje całą hierarchię SwiftUI i formularz,
/// więc po nim nic z katalogu systemu nie działa.
@MainActor
public final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let host: DaemonHost
    private let runLog: RunLog
    private let recorder: AppStateRecorder
    private let catalog: any SystemCatalog
    private let model: MainWindowModel
    private var statusBar: StatusBarController?
    private var window: NSWindow?
    private var shortcutsTask: Task<Void, Never>?
    private var runsTask: Task<Void, Never>?
    private var sourceStatusTask: Task<Void, Never>?
    /// Zapisy z GUI w drodze do demona: lista w modelu jest od nich nowsza, więc nie wolno jej nadpisać.
    private var savesInFlight = 0

    /// Przeładowanie `triggers.yaml` po zapisie z GUI. Ustawia je właściciel, bo zna logowanie.
    public var reloadAfterSave: (@Sendable () async -> Void)?
    /// Wstrzymanie i wznowienie z menu: pozostałe silniki (np. reguły plikowe) idą za demonem.
    public var onPausedChanged: (@Sendable (Bool) async -> Void)?
    /// „Zakończ”: zatrzymuje demona i kończy proces.
    public var onQuit: (() -> Void)? { didSet { quitRelay.action = onQuit } }
    private let quitRelay: QuitRelay

    public init(
        host: DaemonHost, runLog: RunLog, stateStore: AppStateStore, triggerStore: TriggerFileStore,
        loginItem: LoginItem, catalog: any SystemCatalog, initialTriggers: [Trigger], initialState: AppState,
        configURL: URL, triggersURL: URL, logURL: URL,
        notifier: (any NotificationPosting)?, fileRules: (any FileRulesServing)? = nil, onVerbose: @escaping @Sendable (Bool) -> Void
    ) {
        let recorder = AppStateRecorder(store: stateStore, initial: initialState)
        self.host = host
        self.runLog = runLog
        self.recorder = recorder
        self.catalog = catalog
        let list = TriggerListModel(
            triggers: initialTriggers, save: { try triggerStore.save($0) }, lastRuns: initialState.lastRuns)
        // Zamknięcie z przycisku „Uruchom ponownie” idzie tą samą drogą co „Zakończ” (`onQuit`), ustawianą po `super.init`.
        let quitRelay = QuitRelay()
        let chipRelay = QuitRelay()
        var sendTest: (@MainActor () async throws -> Void)?
        if let notifier {
            sendTest = { try await notifier.post(title: "autoMate", body: L("Powiadomienie testowe")) }
        }
        var restart: (@MainActor () -> Void)?
        if Self.canRelaunch {
            restart = { if Self.scheduleRelaunch() { quitRelay.quit() } }
        }
        let permissions = PermissionsModel(
            catalog: LivePermissionCatalog(), sendTest: sendTest,
            restart: restart,
            onChanged: { Task { await host.retryFailedSources() } })
        self.quitRelay = quitRelay
        let settings = SettingsModel(
            loginItem: loginItem, verbose: initialState.verbose, configPath: configURL.path, logPath: logURL.path,
            onVerbose: { enabled in
                onVerbose(enabled)
                Task { await recorder.setVerbose(enabled) }
            },
            openConfig: { Self.openInTextEditor(configURL) },
            openLog: { FileManager.default.fileExists(atPath: logURL.path) && NSWorkspace.shared.open(logURL) },
            configExists: { FileManager.default.fileExists(atPath: configURL.path) },
            permissions: permissions,
            onChipMode: { chipRelay.action?() })
        self.model = MainWindowModel(
            list: list, settings: settings, catalog: catalog,
            actions: WindowActions(
                runNow: { await host.runNow($0, event: $1, detail: $2) },
                sendNotification: { title, body in
                    guard let notifier else { throw NotificationsUnavailable() }
                    try await notifier.post(title: title, body: body)
                },
                openTriggersFile: { Self.openInTextEditor(triggersURL) }),
            triggersPath: triggersURL.path)
        super.init()
        if let fileRules {
            model.fileRulesService = fileRules
            let filesModel = FileRulesModel(service: fileRules)
            model.fileRules = filesModel
            SyncModel.shared.onApplied = { name in
                guard name == .fileRules else { return }
                Task { await filesModel.refreshFromDisk() }
            }
        }
        model.status = AppStatus(paused: initialState.paused, startupPending: true)
        list.onSaved = { [weak self] in self?.triggersSaved() }
        statusBar = StatusBarController(
            model: model,
            actions: .init(
                open: { [weak self] in self?.showWindow() },
                about: { [weak self] in self?.showAbout() },
                togglePause: { [weak self] in self?.togglePause() },
                quit: { [weak self] in
                    guard let self, self.confirmDiscardingEdits(action: L("Zakończ")) else { return }
                    self.onQuit?()
                }))
        chipRelay.action = { [weak self] in self?.statusBar?.chipModeChanged() }
        installMainMenu()
    }

    // MARK: - API dla main.swift

    public func showWindow() {
        let window = self.window ?? makeWindow()
        self.window = window
        if window.contentViewController == nil {
            let hosting = NSHostingController(rootView: MainWindow(model: model))
            hosting.sizingOptions = [.minSize]
            window.contentViewController = hosting
            // Rozmiar i położenie z ostatniego otwarcia; domyślne tylko za pierwszym razem.
            if !window.setFrameUsingName(Self.windowFrameName) {
                window.setContentSize(NSSize(width: 980, height: 680))
                window.center()
            }
        }
        // Z otwartym oknem aplikacja jest w Docku i w przełączniku ⌘Tab; po zamknięciu wraca do samego paska menu.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Aktywacja jest „uprzejma”: gdy aktywna aplikacja nie ustąpi (druga instancja), okno i tak ma wyjść na wierzch.
        window.orderFrontRegardless()
        refreshKnownShortcuts()
        observeSourceStatuses()
        retryFailedSources()
    }

    @objc func showAbout() {
        model.openSettings(tab: .about)
        showWindow()
    }

    @objc private func showSettings() {
        model.openSettings()
        showWindow()
    }

    /// Stan po starcie: pełen raport i wyzwalacze z demona.
    public func setStatus(_ report: LoadReport) {
        model.status.finishStartup(report)
        statusBar?.refreshIcon()
        Task { await refreshFromHost() }
    }

    /// Po przeładowaniu: raport dotyczy tylko sprawdzonych plików.
    public func didReload(_ report: LoadReport, checkedConfig: Bool, checkedTriggers: Bool) async {
        model.status.apply(report, checkedConfig: checkedConfig, checkedTriggers: checkedTriggers)
        statusBar?.refreshIcon()
        await refreshFromHost()
    }

    /// Subskrypcja przed startem demona: nie gubi pierwszych uruchomień. Zapis `state.json` idzie przez
    /// aktora, poza głównym wątkiem.
    public func observeRuns() async {
        let updates = await runLog.updates()
        let recorder = self.recorder, runLog = self.runLog
        runsTask = Task { [weak self] in
            for await run in updates {
                self?.model.list.lastRuns[run.triggerID] = run
                await recorder.setLastRuns(await runLog.all())
            }
        }
    }

    // MARK: - NSApplicationDelegate

    /// Powrót z Ustawień po przyznaniu zgody: źródło startuje od razu, bez restartu i odpytywania.
    public func applicationDidBecomeActive(_ notification: Notification) {
        retryFailedSources()
        SyncModel.shared.syncNow()
        if let filesModel = model.fileRules { Task { await filesModel.refreshFromDisk() } }
    }

    /// `open` działającej aplikacji nie tworzy drugiego procesu, tylko przysyła „reopen”.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    /// Wylogowanie lub zamknięcie systemu: demon ma się zatrzymać jak przy SIGTERM; `onQuit` kończy proces.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // ⌘Q i wylogowanie też pytają o niezapisany formularz (wcześniej zmiany ginęły bez słowa)
        guard confirmDiscardingEdits(action: L("Zakończ")) else { return .terminateCancel }
        guard let onQuit else { return .terminateNow }
        onQuit()
        return .terminateLater
    }

    // MARK: - NSWindowDelegate

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmDiscardingEdits(action: L("Zamknij"))
    }

    /// Formularz wyzwalacza albo reguły plikowej ma niezapisane zmiany.
    var hasUnsavedEdits: Bool { model.editor?.hasChanges == true || model.fileRules?.hasUnsavedChanges == true }

    /// `true`, gdy można iść dalej: nic nie jest niezapisane albo użytkownik zgodził się porzucić zmiany.
    func confirmDiscardingEdits(action: String) -> Bool {
        guard hasUnsavedEdits else { return true }
        showWindow()
        let alert = NSAlert()
        alert.messageText = L("Porzucić niezapisane zmiany?")
        alert.informativeText = L("Formularz ma zmiany, których nie zapisano.")
        alert.addButton(withTitle: L("Wróć do edycji"))
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    public func windowWillClose(_ notification: Notification) {
        shortcutsTask?.cancel()
        shortcutsTask = nil
        sourceStatusTask?.cancel()
        sourceStatusTask = nil
        model.list.sourceStatuses = [:]
        model.windowClosed()
        // Zdjęcie widoków kończy ich zadania `.task` (wczytywanie list do formularza).
        window?.contentViewController = nil
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Prywatne

    private func retryFailedSources() {
        let host = self.host
        Task { await host.retryFailedSources() }
    }

    /// Tylko przy otwartym oknie: po jego zamknięciu nic nie obserwuje demona.
    private func observeSourceStatuses() {
        guard sourceStatusTask == nil else { return }
        let host = self.host, list = model.list
        sourceStatusTask = Task {
            for await statuses in await host.sourceStatuses() {
                list.sourceStatuses = statuses
            }
        }
    }

    private func togglePause() { setPaused(!model.status.paused) }

    public var isPaused: Bool { model.status.paused }

    /// Wstrzymanie lub wznowienie (menu paska i Skróty): jedna ścieżka dla obu.
    public func setPaused(_ paused: Bool) {
        guard paused != model.status.paused else { return }
        model.status.paused = paused
        statusBar?.refreshIcon()
        let host = self.host, recorder = self.recorder
        Task {
            await recorder.setPaused(paused)
            await host.setPaused(paused)
            await onPausedChanged?(paused)
        }
    }

    private func triggersSaved() {
        guard let reloadAfterSave else { return }
        savesInFlight += 1
        Task {
            await reloadAfterSave()
            savesInFlight -= 1
            await refreshFromHost()
        }
    }

    private func refreshFromHost() async {
        let names = await host.ruleNames()
        let triggers = await host.triggers()
        model.ruleNames = names
        // Przed raportem startu host nie ma jeszcze listy, a model pokazuje tę odczytaną z pliku.
        guard savesInFlight == 0, !model.status.startupPending else { return }
        model.applyExternal(triggers)
        await pruneRuns()
    }

    /// Usunięte wyzwalacze znikają też z `state.json`. Przed raportem startu i przy zepsutym pliku lista nie
    /// jest miarodajna, więc nic nie kasujemy.
    private func pruneRuns() async {
        guard !model.status.startupPending, model.status.triggersError == nil else { return }
        let ids = Set(model.list.triggers.map(\.id))
        if await runLog.prune(keeping: ids) { await recorder.setLastRuns(await runLog.all()) }
    }

    /// Lista skrótów przy otwarciu okna: oznacza na liście wyzwalacze z brakującym skrótem.
    private func refreshKnownShortcuts() {
        shortcutsTask?.cancel()
        let catalog = self.catalog, list = model.list
        shortcutsTask = Task {
            guard let shortcuts = try? await catalog.shortcuts(), !Task.isCancelled else { return }
            list.knownShortcuts = shortcuts
        }
    }

    private static let windowFrameName = "autoMateMainWindow"

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "autoMate"
        // Motywy z Intermezzo są ciemne: formanty systemowe mają być w ciemnym wyglądzie niezależnie od ustawień Maca.
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName(Self.windowFrameName)
        return window
    }

    /// Aplikacja bez paska menu też potrzebuje menu głównego: inaczej w polach tekstowych nie działają ⌘C/⌘V/⌘Z, a okna nie zamknie ⌘W.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("O autoMate"), action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: L("Ustawienia…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Zamknij okno"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Ukryj autoMate"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        // ⌘Q idzie przez `applicationShouldTerminate`: pyta o niezapisany formularz i zatrzymuje demona jak „Zakończ” w menu paska.
        appMenu.addItem(withTitle: L("Zakończ autoMate"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: L("Edycja"))
        edit.addItem(withTitle: L("Cofnij"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: L("Ponów"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Wytnij"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Kopiuj"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Wklej"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Zaznacz wszystko"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Jak aplikację da się uruchomić ponownie z tej instancji.
    private enum Relaunch { case launchdKicksItself, afterExit, unavailable }

    private nonisolated static var relaunchKind: Relaunch {
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "pl.automate.daemon" { return .launchdKicksItself }
        return Bundle.main.bundlePath.hasSuffix(".app") ? .afterExit : .unavailable
    }

    nonisolated static var canRelaunch: Bool { relaunchKind != .unavailable }

    /// Restart aplikacji. Zwraca `true`, gdy trzeba jeszcze zamknąć bieżący proces (`.afterExit`).
    /// - Pod launchd: `launchctl kickstart -k` (to samo, co przy wdrożeniu): launchd sam zatrzymuje zadanie i uruchamia je od nowa.
    ///   Pomocniczy proces po zakończeniu zadania mógłby zostać zabity razem z jego grupą procesów, więc tu nic nie czeka.
    /// - Poza launchd: pomocniczy `sh` czeka na zakończenie **tego procesu** (po jego PID, nie stałą liczbę sekund), potem
    ///   `open -n`. Stałe opóźnienie ścigało się z blokadą pojedynczej instancji: zamknięcie potrafi trwać kilka sekund, a nowa
    ///   instancja, widząc jeszcze starą, tylko prosiła ją o pokazanie okna i kończyła się. Czekanie ma limit 15 s.
    /// Dane (PID, ścieżka pakietu, identyfikator użytkownika) idą jako argumenty, nie w treści skryptu.
    private nonisolated static func scheduleRelaunch() -> Bool {
        let process = Process()
        switch relaunchKind {
        case .unavailable:
            return false
        case .launchdKicksItself:
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["kickstart", "-k", "gui/\(getuid())/pl.automate.daemon"]
        case .afterExit:
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                "-c", "n=0; while kill -0 \"$2\" 2>/dev/null && [ $n -lt 75 ]; do sleep 0.2; n=$((n+1)); done; /usr/bin/open -n \"$1\"",
                "sh", Bundle.main.bundlePath, String(getpid()),
            ]
        }
        do {
            try process.run()
        } catch {
            return false
        }
        return relaunchKind == .afterExit
    }

    /// `open -t` wybiera domyślny edytor tekstu, a YAML zwykle nie ma przypisanej aplikacji. Bez powłoki.
    private nonisolated static func openInTextEditor(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-t", url.path]
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }
}

private struct NotificationsUnavailable: LocalizedError {
    var errorDescription: String? { L("powiadomienia działają tylko z pakietu .app") }
}

/// Pośrednik do `onQuit`, który ustawia się dopiero po utworzeniu kontrolera (model uprawnień powstaje wcześniej).
@MainActor final class QuitRelay {
    var action: (() -> Void)?
    func quit() { action?() }
}
