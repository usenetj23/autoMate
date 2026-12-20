import AutoMateApp
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

/// Rejestr plików i uruchomień, które model przekazał na zewnątrz.
private final class Spy: @unchecked Sendable {
    private let lock = NSLock()
    private var savedLists: [[Trigger]] = []
    private var runs: [(UUID, TriggerEvent, String?)] = []
    private var notices: [String] = []
    var saveFailure: (any Error)?
    var saves: [[Trigger]] { lock.withLock { savedLists } }
    var ranEvents: [TriggerEvent] { lock.withLock { runs.map(\.1) } }
    var ranDetails: [String?] { lock.withLock { runs.map(\.2) } }
    var notifications: [String] { lock.withLock { notices } }
    func save(_ triggers: [Trigger]) throws {
        if let saveFailure { throw saveFailure }
        lock.withLock { savedLists.append(triggers) }
    }
    func run(_ id: UUID, _ event: TriggerEvent, _ detail: String?) { lock.withLock { runs.append((id, event, detail)) } }
    func notify(_ title: String, _ body: String) { lock.withLock { notices.append("\(title)|\(body)") } }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0
    private var value: Bool
    init(result: Bool) { value = result }
    var count: Int { lock.withLock { opens } }
    var result: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    func open() -> Bool { lock.withLock { opens += 1; return value } }
}

private struct DiskFull: LocalizedError { var errorDescription: String? { "dysk pełny" } }

@MainActor @Suite struct MainWindowModelTests {
    private let spy = Spy()

    private func makeModel(_ triggers: [Trigger] = []) -> MainWindowModel {
        let spy = self.spy
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("automate-window-\(UUID().uuidString)")
        let settings = SettingsModel(
            loginItem: LoginItem(
                plistURL: directory.appendingPathComponent("a.plist"), executablePath: "/x", logPath: "/y"),
            verbose: false, configPath: "/c", logPath: "/y", onVerbose: { _ in }, openConfig: { true }, openLog: { true })
        return MainWindowModel(
            list: TriggerListModel(triggers: triggers, save: { try spy.save($0) }),
            settings: settings, catalog: FakeCatalog(),
            actions: WindowActions(
                runNow: { spy.run($0, $1, $2) },
                sendNotification: { spy.notify($0, $1) }))
    }

    private func vpn(_ name: String, shortcut: String? = "S") -> Trigger {
        Trigger(
            name: name, kind: .vpn(services: [NamedRef(id: "v", name: "Firma")]), events: [.connected],
            defaultAction: shortcut.map { TriggerAction(shortcut: ShortcutRef(name: $0)) })
    }

    // MARK: nawigacja

    @Test func selectingTriggerOpensEditorAndLeavingCloses() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        #expect(model.editor?.draft == trigger)
        #expect(model.editor?.isNew == false)
        model.navigate(to: .settings)
        #expect(model.editor == nil)
        #expect(model.route == .settings)
    }

    @Test func unsavedChangesHoldNavigationUntilDecision() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "B"

        model.navigate(to: .add)
        #expect(model.route == .trigger(trigger.id))
        #expect(model.pendingRoute == .add)

        model.keepEditing()
        #expect(model.pendingRoute == nil)
        #expect(model.editor?.draft.name == "B")

        model.navigate(to: .add)
        model.discardAndContinue()
        #expect(model.route == .add)
        #expect(model.editor == nil)
    }

    @Test func beginAddingCreatesNewDraftWithFreeName() {
        let model = makeModel([vpn("VPN")])
        model.beginAdding(kindID: "vpn")
        #expect(model.editor?.draft.name == "VPN 2")
        #expect(model.editor?.isNew == true)
        model.beginAdding(kindID: "nie-ma-takiego-typu")     // nieznany typ: nic się nie dzieje
        #expect(model.editor?.draft.kind == .vpn(services: []))
    }

    @Test func saveBlockedUntilFirstReport() throws {
        let existing = vpn("Istniejący")
        let model = makeModel([existing])
        model.status = AppStatus(startupPending: true)

        model.beginAdding(kindID: "power")
        model.saveEditor()
        #expect(spy.saves.isEmpty)
        #expect(model.list.saveError?.contains("wczytuje") == true)

        model.status.finishStartup(LoadReport())
        #expect(model.list.saveBlockedReason == nil)
        #expect(model.list.saveError == nil)
        model.saveEditor()
        let saved = try #require(spy.saves.last)
        #expect(saved.contains(existing))
        #expect(saved.count == 2)
    }

    @Test func brokenFileMessageNamesPathAndOffersOpen() {
        let spy = self.spy
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("automate-window-\(UUID().uuidString)")
        let opens = Box(result: false)
        let model = MainWindowModel(
            list: TriggerListModel(triggers: [], save: { try spy.save($0) }),
            settings: SettingsModel(
                loginItem: LoginItem(plistURL: directory.appendingPathComponent("a.plist"), executablePath: "/x", logPath: "/y"),
                verbose: false, configPath: "/c", logPath: "/y", onVerbose: { _ in }, openConfig: { true }, openLog: { true }),
            catalog: FakeCatalog(),
            actions: WindowActions(
                runNow: { _, _, _ in }, sendNotification: { _, _ in }, openTriggersFile: { opens.open() }),
            triggersPath: "/k/triggers.yaml")
        model.status.triggersError = "zepsuty"
        #expect(model.list.saveBlockedReason?.contains("/k/triggers.yaml") == true)

        model.openTriggersFile()
        #expect(opens.count == 1)
        #expect(model.openTriggersError?.contains("/k/triggers.yaml") == true)

        opens.result = true
        model.openTriggersFile()
        #expect(model.openTriggersError == nil)
    }

    @Test func startupWithBrokenFileStaysBlocked() {
        let model = makeModel()
        model.status = AppStatus(startupPending: true)
        model.status.finishStartup(LoadReport(triggersError: "zepsuty"))
        #expect(model.list.saveBlockedReason?.contains("błąd") == true)
    }

    /// Reguły i wyzwalacze mają osobne silniki, więc wspólna nazwa nie jest konfliktem.
    @Test func ruleNamesDoNotBlockTriggerNames() {
        let model = makeModel()
        model.ruleNames = ["Reguła"]
        model.beginAdding(kindID: "power")
        model.editor?.draft.name = "Reguła"
        #expect(!(model.editor?.validationErrors.contains { $0.contains("zajęta") } ?? true))
        model.beginAdding(kindID: "vpn")
        model.ruleNames = ["VPN"]
        #expect(model.editor?.draft.name == "VPN")
    }

    // MARK: zapis

    @Test func savePersistsNormalizedDraftAndClearsChanges() {
        let model = makeModel()
        model.beginAdding(kindID: "power")
        model.editor?.draft.name = " Zasilacz "
        model.saveEditor()
        #expect(spy.saves.last?.map(\.name) == ["Zasilacz"])
        #expect(model.list.triggers.map(\.name) == ["Zasilacz"])
        #expect(model.editor?.hasChanges == false)
    }

    @Test func failedSaveKeepsDraftAndReportsError() {
        spy.saveFailure = DiskFull()
        let model = makeModel()
        model.beginAdding(kindID: "power")
        model.saveEditor()
        #expect(model.list.triggers.isEmpty)
        #expect(model.editor?.hasChanges == true)
        #expect(model.list.saveError?.contains("dysk pełny") == true)
    }

    @Test func brokenTriggersFileBlocksSaving() {
        // Lista pochodzi z ostatniej dobrej wersji, więc zapis skasowałby to, co użytkownik ma w pliku.
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.status = AppStatus(triggersError: "zły YAML")
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "B"
        model.saveEditor()
        #expect(spy.saves.isEmpty)
        #expect(model.list.saveError?.contains("triggers.yaml") == true)

        model.status = AppStatus()
        model.saveEditor()
        #expect(spy.saves.last?.first?.name == "B")
    }

    @Test func saveErrorFromBlockClearsWhenFileIsFixed() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.status = AppStatus(triggersError: "zły YAML")
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "B"
        model.saveEditor()
        #expect(model.list.saveError != nil)

        model.status = AppStatus()
        #expect(model.list.saveError == nil)
    }

    @Test func otherSaveErrorSurvivesFixedFile() {
        spy.saveFailure = DiskFull()
        let model = makeModel()
        model.status = AppStatus(triggersError: "zły YAML")
        model.status = AppStatus()
        model.beginAdding(kindID: "power")
        model.saveEditor()
        let message = model.list.saveError
        model.status = AppStatus(triggersError: "zły YAML")
        model.status = AppStatus()
        #expect(message?.contains("dysk pełny") == true)
        #expect(model.list.saveError == message)
    }

    @Test func savedNewTriggerCanBeDeletedRightAway() {
        let model = makeModel()
        model.beginAdding(kindID: "power")
        model.saveEditor()
        #expect(model.editor?.isNew == false)
        model.deleteEditing()
        #expect(model.list.triggers.isEmpty)
    }

    @Test func cancelRevertsExistingAndDropsNew() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "B"
        model.cancelEditor()
        #expect(model.editor?.draft.name == "A")
        #expect(model.editor?.hasChanges == false)

        model.beginAdding(kindID: "power")
        model.cancelEditor()
        #expect(model.editor == nil)
        #expect(model.route == .add)
    }

    @Test func deleteRemovesTriggerAndClosesForm() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.deleteEditing()
        #expect(model.list.triggers.isEmpty)
        #expect(model.route == .none)
    }

    @Test func toggleRefreshesCleanFormOnly() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.toggleEnabled(trigger)
        #expect(model.editor?.draft.enabled == false)
        model.editor?.draft.name = "B"
        model.toggleEnabled(model.list.triggers[0])
        #expect(model.editor?.draft.name == "B")
        #expect(model.list.triggers[0].enabled)
    }

    // MARK: uruchomienia

    @Test func runNowPassesEventAndSampleDetail() async {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        await model.runNow(.connected)
        #expect(spy.ranEvents == [.connected])
        #expect(spy.ranDetails == ["Firma"])
        #expect(!model.isRunningNow)
    }

    @Test func testNotificationReportsResult() async {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        await model.sendTestNotification()
        #expect(spy.notifications == ["autoMate|Test powiadomień"])
        #expect(model.notificationMessage != nil)
    }

    // MARK: licznik

    @Test func activeCountIsZeroWhenPaused() {
        var off = vpn("B")
        off.enabled = false
        let model = makeModel([vpn("A"), off])
        #expect(model.activeTriggerCount == 1)
        model.status.paused = true
        #expect(model.activeTriggerCount == 0)
    }

    // MARK: zmiany z zewnątrz

    @Test func externalEditUpdatesListAndCleanForm() {
        let trigger = vpn("A")
        var changed = trigger
        changed.name = "Z pliku"
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.applyExternal([changed])
        #expect(model.list.triggers.map(\.name) == ["Z pliku"])
        #expect(model.editor?.draft.name == "Z pliku")
    }

    @Test func externalEditKeepsUnsavedDraft() {
        let trigger = vpn("A")
        var changed = trigger
        changed.name = "Z pliku"
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "Moje"
        model.applyExternal([changed])
        #expect(model.editor?.draft.name == "Moje")
    }

    @Test func externalRemovalClosesCleanForm() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.applyExternal([])
        #expect(model.route == .none)
    }

    @Test func ownSaveEchoDoesNotRebuildForm() throws {
        let model = makeModel()
        model.beginAdding(kindID: "power")
        model.saveEditor()
        let editor = try #require(model.editor)
        model.applyExternal(model.list.triggers)
        #expect(model.editor === editor)
    }

    @Test func windowClosedDropsEditor() {
        let trigger = vpn("A")
        let model = makeModel([trigger])
        model.navigate(to: .trigger(trigger.id))
        model.editor?.draft.name = "B"
        model.windowClosed()
        #expect(model.editor == nil)
        #expect(model.route == .none)
    }

    // MARK: lista

    @Test func shortcutProblemAfterListLoaded() {
        let trigger = vpn("A", shortcut: "Znikły")
        let model = makeModel([trigger])
        #expect(model.list.shortcutProblem(for: trigger) == nil)
        model.list.knownShortcuts = []
        #expect(model.list.shortcutProblem(for: trigger)?.contains("Znikły") == true)
    }

    @Test func applyExternalDoesNotSave() {
        let model = makeModel()
        model.list.applyExternal([vpn("A")])
        #expect(spy.saves.isEmpty)
        #expect(model.list.triggers.count == 1)
    }

    @Test func onSavedFiresOnlyOnSuccess() throws {
        let model = makeModel()
        final class Box { var count = 0 }
        let box = Box()
        model.list.onSaved = { box.count += 1 }
        try model.list.upsert(vpn("A"))
        #expect(box.count == 1)
        spy.saveFailure = DiskFull()
        #expect(throws: DiskFull.self) { try model.list.upsert(vpn("B")) }
        #expect(box.count == 1)
    }
}

@MainActor @Suite struct SettingsModelTests {
    private func makeModel(open: Bool = true, verbose: @escaping (Bool) -> Void = { _ in }) -> (SettingsModel, URL) {
        let plist = FileManager.default.temporaryDirectory
            .appendingPathComponent("automate-settings-\(UUID().uuidString)/agent.plist")
        let model = SettingsModel(
            loginItem: LoginItem(plistURL: plist, executablePath: "/x/automate", logPath: "/y/log"),
            verbose: false, configPath: "/c", logPath: "/y/log", onVerbose: verbose,
            openConfig: { open }, openLog: { open })
        return (model, plist)
    }

    @Test func loginToggleWritesAndRemovesPlist() {
        let (model, plist) = makeModel()
        #expect(!model.isLoginEnabled)
        model.setLoginEnabled(true)
        #expect(model.isLoginEnabled)
        #expect(FileManager.default.fileExists(atPath: plist.path))
        model.setLoginEnabled(false)
        #expect(!model.isLoginEnabled)
        #expect(!FileManager.default.fileExists(atPath: plist.path))
    }

    @Test func failedLoginChangeShowsErrorAndRealState() {
        let model = SettingsModel(
            loginItem: LoginItem(
                plistURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist"),
                executablePath: "wzgledna", logPath: "/y"),
            verbose: false, configPath: "/c", logPath: "/y", onVerbose: { _ in }, openConfig: { true }, openLog: { true })
        model.setLoginEnabled(true)
        #expect(!model.isLoginEnabled)
        #expect(model.error != nil)
    }

    @Test func verboseGoesToCallback() {
        final class Box { var value: Bool? }
        let box = Box()
        let (model, _) = makeModel(verbose: { box.value = $0 })
        model.setVerbose(true)
        #expect(model.verbose)
        #expect(box.value == true)
    }

    @Test func openConfigWithoutFileExplainsAndDoesNotOpen() {
        final class Box { var opened = false }
        let box = Box()
        let model = SettingsModel(
            loginItem: LoginItem(plistURL: URL(fileURLWithPath: "/tmp/nieuzywany.plist"), executablePath: "/x", logPath: "/y"),
            verbose: false, configPath: "/c/config.yaml", logPath: "/y", onVerbose: { _ in },
            openConfig: { box.opened = true; return true }, openLog: { true }, configExists: { false })
        model.openConfig()
        #expect(!box.opened)
        #expect(model.error?.contains("/c/config.yaml") == true)
        #expect(model.error?.contains("opcjonalne") == true)
    }

    @Test func failedOpenShowsMessage() {
        let (model, _) = makeModel(open: false)
        model.openLog()
        #expect(model.error?.contains("/y/log") == true)
        model.openConfig()
        #expect(model.error?.contains("/c") == true)
    }
}
