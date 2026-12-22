import AppKit
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct NewKindEditorTests {
    private func editor(_ id: String, catalog: FakeCatalog = FakeCatalog(), now: Date = Date()) -> TriggerEditorModel {
        TriggerEditorModel(
            draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: catalog, now: { now })
    }

    // MARK: szkice

    @Test func draftsOfEveryNewKindAreStartingPoints() {
        for id in ["wifi", "lan", "focus", "sun", "usb", "volume", "audio", "camera", "folder", "hotkey", "engf", "messageReceived"] {
            let draft = Trigger.newDraft(kindID: id, existingNames: [])
            #expect(draft?.kind.typeName == id, "\(id)")
            #expect(draft?.enabled == true)
            #expect(draft?.runWhenLocked == true)
        }
    }

    @Test func aMessageDraftIsInvalidUntilSendersAreChosenOrEveryoneIsAllowed() {
        let model = editor("messageReceived")
        #expect(model.validationErrors.contains { $0.contains("nadawc") })
        model.addMessageSender("+48 500 100 200")
        #expect(model.validationErrors.filter { $0.contains("nadawc") }.isEmpty)
        model.removeMessageSender("+48 500 100 200")
        #expect(!model.validationErrors.isEmpty)
        model.messageAnySender = true
        #expect(model.validationErrors.filter { $0.contains("nadawc") }.isEmpty)
    }

    @Test func sendersAreAddedOnceTrimmedAndAsFragmentsWithATilde() {
        let model = editor("messageReceived")
        model.addMessageSender("  ania@example.com ")
        model.addMessageSender("ania@example.com")
        model.addMessageSender("   ")
        #expect(model.selectedChoices.map(\.id) == ["ania@example.com"])
        model.addNamePattern("bank")
        #expect(model.selectedChoices.map(\.id) == ["ania@example.com", "~bank"])
        model.toggleChoice(NamedRef(id: "~bank", name: "x"))
        #expect(model.selectedChoices.map(\.id) == ["ania@example.com"])
    }

    @Test func theTextFilterIsOptionalAndEditable() {
        let model = editor("messageReceived")
        #expect(!model.messageTextFilterEnabled)
        model.messageTextFilterEnabled = true
        model.messageTextPattern.value = "pilne"
        model.messageTextPattern.mode = .prefix
        guard case .messageReceived(let spec) = model.draft.kind else { Issue.record("zły rodzaj"); return }
        #expect(spec.text == TextPattern(mode: .prefix, value: "pilne"))
        model.messageTextFilterEnabled = false
        guard case .messageReceived(let cleared) = model.draft.kind else { return }
        #expect(cleared.text == nil)
    }

    @Test func folderAndHotkeyDraftsAreInvalidUntilFilled() {
        #expect(!editor("folder").validationErrors.isEmpty)
        #expect(!editor("hotkey").validationErrors.isEmpty)
        let folder = editor("folder")
        folder.folderPath = "/Users/x/Pobrane"
        #expect(folder.validationErrors.filter { $0.contains("folder") }.isEmpty)
    }

    @Test func audioDraftStartsWithFiveSecondsAndPlayingEvents() {
        let draft = Trigger.newDraft(kindID: "audio", existingNames: [])
        #expect(draft?.kind == .audio(minPlaying: .seconds(5)))
        #expect(draft?.events == [.startPlaying, .stopPlaying])
    }

    @Test func sunDraftIsSunsetOnly() {
        let draft = Trigger.newDraft(kindID: "sun", existingNames: [])
        #expect(draft?.events == [.sunset])
        #expect(draft?.kind == .sun(SunSpec(event: .sunset)))
    }

    // MARK: listy wyboru

    @Test func loadFetchesOnlyTheListForTheKind() async {
        let expected: [String: Set<String>] = [
            "wifi": ["shortcuts", "wifi"], "usb": ["shortcuts", "usb"], "volume": ["shortcuts", "volumes"],
            "engf": ["shortcuts"],
            "camera": ["shortcuts", "cameras"], "sun": ["shortcuts", "coordinate"], "lan": ["shortcuts"],
            "focus": ["shortcuts"], "audio": ["shortcuts"], "folder": ["shortcuts"], "hotkey": ["shortcuts"], "messageReceived": ["shortcuts"],
            "reminder": ["shortcuts", "reminders"], "clipboard": ["shortcuts", "apps"],
        ]
        for (id, calls) in expected {
            let catalog = FakeCatalog()
            await editor(id, catalog: catalog).load()
            #expect(catalog.log.calls == calls, "\(id)")
        }
    }

    @Test func reminderListsCanBeChosenAndTheDayTimeIsKept() async {
        var catalog = FakeCatalog()
        catalog.reminderResult = .success([NamedRef(id: "l1", name: "Zakupy")])
        let model = editor("reminder", catalog: catalog)
        await model.load()
        #expect(model.deniedPermission == nil && model.validationErrors.isEmpty)       // bez zaznaczenia: dowolna lista
        model.reminderDayTime = Calendar.current.date(bySettingHour: 7, minute: 30, second: 0, of: model.currentDate)!
        model.toggleChoice(NamedRef(id: "l1", name: "Zakupy"))
        #expect(model.draft.kind == .reminder(ReminderSpec(lists: [NamedRef(id: "l1", name: "Zakupy")], dayMinutes: 450)))
        #expect(model.sampleItem == "Zakupy")
    }

    @Test func clipboardDraftIsPrivateByDefault() async {
        var catalog = FakeCatalog()
        catalog.apps = [NamedRef(id: "x.vault", name: "Vault")]
        let model = editor("clipboard", catalog: catalog)
        await model.load()
        #expect(model.validationErrors.isEmpty && !model.clipboardIncludesText && model.sampleDetail == "text")
        #expect(model.draft.kind == .clipboard(ClipboardSpec(ignoredApps: ClipboardSpec.defaultIgnoredApps)))
        model.toggleIgnoredApp(NamedRef(id: "x.vault", name: "Vault"))
        model.clipboardIncludesText = true
        guard case .clipboard(let spec) = model.draft.kind else { Issue.record("zły rodzaj"); return }
        #expect(spec.includeText && Set(spec.ignoredApps.map(\.id)) == ["com.apple.Passwords", "x.vault"])
        #expect(model.ignoredAppRows(query: "Vault").first?.isSelected == true)
    }

    @Test func deniedRemindersShowThePermissionNotice() async {
        var catalog = FakeCatalog()
        catalog.reminderResult = .failure(SourceError.denied(.reminders))
        let model = editor("reminder", catalog: catalog)
        await model.load()
        #expect(model.deniedPermission == .reminders && !model.calendarsDenied)
    }

    @Test func choiceRowsMixSystemItemsAndOfflineSelection() async {
        var catalog = FakeCatalog()
        catalog.usbList = [NamedRef(id: "05ac:12a8", name: "iPhone")]
        let model = editor("usb", catalog: catalog)
        model.draft.kind = .usb(devices: [NamedRef(id: "0781:5583", name: "SanDisk")])
        await model.load()
        let rows = model.choiceRows
        #expect(rows.map(\.ref.id) == ["0781:5583", "05ac:12a8"])
        #expect(rows[0].isSelected && !rows[0].isMissing)       // odłączone urządzenie to nie „brak w systemie”
        #expect(model.isChoiceAvailable(NamedRef(id: "05ac:12a8", name: "iPhone")))
        #expect(!model.isChoiceAvailable(NamedRef(id: "0781:5583", name: "SanDisk")))
    }

    @Test func toggleChoiceAddsAndRemovesForEachListKind() {
        let ref = NamedRef(id: "x", name: "X")
        for id in ["wifi", "usb", "volume", "camera"] {
            let model = editor(id)
            model.toggleChoice(ref)
            #expect(model.selectedChoices == [ref], "\(id)")
            model.toggleChoice(ref)
            #expect(model.selectedChoices.isEmpty, "\(id)")
        }
    }

    @Test func emptySelectionIsValidAndMeansAny() {
        for id in ["wifi", "usb", "volume", "camera", "lan", "focus", "engf"] {
            #expect(editor(id).validationErrors.filter { $0.contains("co najmniej") }.isEmpty, "\(id)")
        }
    }

    @Test func manualWiFiNetworkIsTrimmedAndNotDuplicated() {
        let model = editor("wifi")
        model.addWiFiNetwork("  Dom  ")
        model.addWiFiNetwork("Dom")
        model.addWiFiNetwork("   ")
        #expect(model.selectedChoices == [NamedRef(id: "Dom", name: "Dom")])
        let other = editor("usb")
        other.addWiFiNetwork("Dom")
        #expect(other.selectedChoices.isEmpty)
    }

    @Test func permissionNoticesForWiFiSunAndFocus() async {
        var catalog = FakeCatalog()
        catalog.denied = [.location, .focus]
        for (id, permission) in [("wifi", Permission.location), ("sun", .location), ("focus", .focus)] {
            let model = editor(id, catalog: catalog)
            await model.load()
            #expect(model.deniedPermission == permission, "\(id)")
        }
        let granted = editor("wifi")
        await granted.load()
        #expect(granted.deniedPermission == nil)
    }

    // MARK: słońce

    @Test func sunEventChangeMovesEventAndOwnAction() {
        let model = editor("sun")
        model.draft.eventActions[.sunset] = TriggerAction(shortcut: ShortcutRef(name: "S"))
        model.sunEvent = .sunrise
        #expect(model.draft.events == [.sunrise])
        #expect(model.draft.eventActions[.sunrise]?.shortcut?.name == "S")
        #expect(model.draft.eventActions[.sunset] == nil)
        #expect(model.validationErrors.filter { $0.contains("niedozwolone") }.isEmpty)
    }

    @Test func sunPreviewUsesTheDaemonRule() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 3))!
        var catalog = FakeCatalog()
        catalog.coordinate = Coordinate(latitude: 52.2297, longitude: 21.0122)
        let model = editor("sun", catalog: catalog, now: now)
        await model.load()
        model.sunEvent = .sunrise
        let base = model.nextSunFire
        #expect(base != nil)
        model.setNumericText("-30", for: .sunOffset)
        #expect(model.nextSunFire == base.map { $0.addingTimeInterval(-1800) })
        #expect(model.nextSunFireText.hasPrefix("Najbliższe odpalenie:"))
    }

    @Test func sunPreviewWithoutLocationExplainsWhy() {
        let model = editor("sun")
        #expect(model.nextSunFire == nil)
        #expect(model.nextSunFireText.contains("Lokalizacja"))
    }

    @Test func sunOffsetFieldAllowsNegativeAndCapsAtTwelveHours() {
        #expect(NumericInput.parse("-45", field: .sunOffset) == .value(-45))
        #expect(NumericInput.parse("720", field: .sunOffset) == .value(720))
        #expect(NumericInput.parse("721", field: .sunOffset).isInvalid)
        let model = editor("sun")
        model.setNumericText("90", for: .sunOffset)
        #expect(model.draft.kind == .sun(SunSpec(event: .sunset, offsetMinutes: 90)))
        model.setNumericText("abc", for: .sunOffset)
        #expect(model.validationErrors.contains { $0.contains("liczby całkowitej") })
    }

    // MARK: audio, folder, skrót

    @Test func audioMinPlayingField() {
        let model = editor("audio")
        model.setNumericText("12", for: .audioMinPlaying)
        #expect(model.draft.kind == .audio(minPlaying: .seconds(12)))
        model.setNumericText("-1", for: .audioMinPlaying)
        #expect(model.validationErrors.contains { $0.contains("ujemne") })
        #expect(NumericInput.parse("3601", field: .audioMinPlaying).isInvalid)
        model.setNumericText("", for: .audioMinPlaying)
        #expect(model.draft.kind == .audio(minPlaying: .zero))
    }

    @Test func hotKeyGetterIsNilForFreshDraftAndRoundTrips() {
        let model = editor("hotkey")
        #expect(model.hotKey == nil)
        let key = HotKey(keyCode: 40, modifiers: HotKey.command, label: "⌘K")
        model.hotKey = key
        #expect(model.hotKey == key)
        #expect(model.validationErrors.filter { $0.contains("klawiszowy") }.isEmpty)
        model.hotKey = nil
        #expect(model.hotKey == nil)
    }

    @Test func detailVisibilityPerKind() {
        for id in ["lan", "focus", "sun", "audio", "hotkey"] { #expect(!editor(id).draft.kind.hasDetail, "\(id)") }
        for id in ["wifi", "usb", "volume", "camera", "folder", "engf"] { #expect(editor(id).draft.kind.hasDetail, "\(id)") }
    }

    @Test func sampleDetailAndInputWords() {
        #expect(editor("folder").sampleDetail.hasSuffix("plik.txt"))
        #expect(editor("audio").inputWords == ["startPlaying", "stopPlaying"])
        #expect(editor("hotkey").inputWords == ["pressed"])
        #expect(editor("camera").inputWords == ["on", "off"])
    }

    @Test func permissionTextsAndSettingsLinks() {
        #expect(Permission.location.settingsURL?.absoluteString.contains("Privacy_LocationServices") == true)
        #expect(Permission.focus.settingsURL?.absoluteString.contains("Privacy_Focus") == true)
        #expect(Permission.location.deniedMessage.contains("lokalizację"))
        #expect(Permission.focus.deniedMessage.contains("skupienia"))
    }
}

@Suite struct HotKeyCaptureTests {
    @Test func commandLetterGivesLabelAndMask() {
        let key = HotKey.captured(keyCode: 40, characters: "k", flags: [.command])
        #expect(key == HotKey(keyCode: 40, modifiers: HotKey.command, label: "⌘K"))
    }

    @Test func modifierOrderInLabelFollowsMacConvention() {
        let key = HotKey.captured(keyCode: 40, characters: "k", flags: [.command, .control, .option, .shift])
        #expect(key?.label == "⌃⌥⇧⌘K")
        #expect(key?.modifiers == HotKey.command | HotKey.shift | HotKey.option | HotKey.control)
    }

    @Test func needsCommandControlOrOption() {
        #expect(HotKey.captured(keyCode: 40, characters: "k", flags: []) == nil)
        #expect(HotKey.captured(keyCode: 40, characters: "K", flags: [.shift]) == nil)
        #expect(HotKey.captured(keyCode: 40, characters: "k", flags: [.option]) != nil)
        #expect(HotKey.captured(keyCode: 40, characters: "k", flags: [.control]) != nil)
    }

    @Test func specialKeysUseTheirSymbols() {
        #expect(HotKey.captured(keyCode: 49, characters: " ", flags: [.control, .option])?.label == "⌃⌥Spacja")
        #expect(HotKey.captured(keyCode: 96, characters: nil, flags: [.command])?.label == "⌘F5")
        #expect(HotKey.captured(keyCode: 126, characters: nil, flags: [.command])?.label == "⌘↑")
    }

    @Test func keysWithoutAName() {
        #expect(HotKey.captured(keyCode: 40, characters: nil, flags: [.command]) == nil)
        #expect(HotKey.captured(keyCode: 40, characters: "", flags: [.command]) == nil)
        #expect(HotKey.captured(keyCode: 200, characters: "x", flags: [.command]) == nil)       // poza zakresem
    }
}

@MainActor @Suite struct Stage5EditorTests {
    private func editor(_ id: String, catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: catalog)
    }

    private let newKinds = ["music", "activity", "mouse", "capture", "network", "idle", "displayCount", "audioOutput", "pressure"]

    @Test func everyNewKindHasADraftWithAllEventsSelected() {
        for id in newKinds {
            let draft = Trigger.newDraft(kindID: id, existingNames: [])
            #expect(draft?.kind.typeName == id, "\(id)")
            #expect(draft?.events == draft?.allowedEvents, "\(id)")
        }
    }

    @Test func draftsAreSafeByDefault() {
        // Lewy przycisk bez klawiszy odpalałby skrót przy każdym kliknięciu, więc szkic zaczyna od środkowego.
        #expect(Trigger.newDraft(kindID: "mouse", existingNames: [])?.kind == .mouse(MouseMatch(button: 2)))
        #expect(Trigger.newDraft(kindID: "idle", existingNames: [])?.kind == .idle(threshold: .seconds(600)))
        #expect(!editor("music").validationErrors.isEmpty)                       // pusty wzorzec
        #expect(editor("mouse").validationErrors.filter { $0.contains("przycisku") }.isEmpty)
    }

    @Test func musicFieldsWriteThroughToTheSpec() {
        let model = editor("music")
        model.musicField = .genre
        model.musicMode = .equals
        model.musicValue = "Jazz"
        #expect(model.draft.kind == .music(MusicSpec(field: .genre, pattern: TextPattern(mode: .equals, value: "Jazz"))))
        #expect(model.validationErrors.filter { $0.contains("utworu") }.isEmpty)
        model.musicMode = .regex
        model.musicValue = "("
        #expect(model.validationErrors.contains { $0.contains("wyrażenie regularne") })
    }

    @Test func mouseModifiersToggleExactlyTheChosenBits() {
        let model = editor("mouse")
        model.mouseButton = 4
        model.toggleMouseModifier(HotKey.option)
        model.toggleMouseModifier(HotKey.control)
        #expect(model.draft.kind == .mouse(MouseMatch(button: 4, modifiers: HotKey.option | HotKey.control)))
        #expect(model.isMouseModifierOn(HotKey.option))
        model.toggleMouseModifier(HotKey.option)
        #expect(!model.isMouseModifierOn(HotKey.option))
        #expect(model.isMouseModifierOn(HotKey.control))
    }

    @Test func captureAndNetworkPickersWriteThrough() {
        let capture = editor("capture")
        capture.captureKind = .microphone
        #expect(capture.draft.kind == .capture(.microphone))
        let network = editor("network")
        network.networkInterface = .cellular
        #expect(network.draft.kind == .network(.cellular))
    }

    @Test func idleMinutesAndDisplayMinimumFields() {
        let idle = editor("idle")
        idle.setNumericText("15", for: .idleMinutes)
        #expect(idle.draft.kind == .idle(threshold: .seconds(900)))
        idle.setNumericText("0", for: .idleMinutes)
        #expect(idle.validationErrors.contains { $0.contains("najmniejsza to 1") })
        #expect(!idle.validationErrors.contains { $0.contains("sekund") }, "pole jest w minutach")
        #expect(NumericInput.parse("1441", field: .idleMinutes).isInvalid)
        #expect(NumericInput.parse("-1", field: .idleMinutes).isInvalid)
        #expect(NumericInput.parse("9", field: .bleAbsent).isInvalid)
        #expect(NumericInput.parse("10", field: .bleAbsent) == .value(10))
        #expect(NumericInput.parse("99", field: .placeRadius).isInvalid)
        #expect(NumericInput.parse("100", field: .placeRadius) == .value(100))

        let displays = editor("displayCount")
        displays.setNumericText("3", for: .displayMinimum)
        #expect(displays.draft.kind == .displayCount(minimum: 3))
        displays.setNumericText("17", for: .displayMinimum)
        #expect(displays.validationErrors.contains { $0.contains("poza zakresem") })
        displays.setNumericText("", for: .displayMinimum)
        #expect(displays.draft.kind == .displayCount(minimum: 0))
        #expect(displays.validationErrors.contains { $0.contains("1…16") })
    }

    @Test func pressureMetricSwitchKeepsALegalLevel() {
        let model = editor("pressure")
        model.pressureLevel = 3
        #expect(model.draft.kind == .pressure(PressureSpec(metric: .thermal, level: 3)))
        model.pressureMetric = .memory                      // pamięć ma tylko poziomy 1…2
        #expect(model.draft.kind == .pressure(PressureSpec(metric: .memory, level: 2)))
        #expect(model.validationErrors.filter { $0.contains("poziom") }.isEmpty)
        model.pressureMetric = .thermal
        #expect(model.draft.kind == .pressure(PressureSpec(metric: .thermal, level: 2)))
        #expect(TriggerEditorModel.pressureLevelName(.thermal, 2) == "Poważny")
        #expect(TriggerEditorModel.pressureLevelName(.memory, 1) == "Ostrzeżenie")
    }

    @Test func audioOutputKindAndDevicesAreIndependent() async {
        var catalog = FakeCatalog()
        catalog.audioOutputList = [NamedRef(id: "bt", name: "AirPods"), NamedRef(id: "spk", name: "Głośniki")]
        let model = editor("audioOutput", catalog: catalog)
        await model.load()
        model.audioOutputKind = .bluetooth
        model.toggleChoice(NamedRef(id: "bt", name: "AirPods"))
        #expect(model.draft.kind == .audioOutput(AudioOutputSpec(kind: .bluetooth, devices: [NamedRef(id: "bt", name: "AirPods")])))
        #expect(model.choiceRows.map(\.ref.id) == ["bt", "spk"])
        #expect(model.choiceRows.first?.isSelected == true)
        model.audioOutputKind = .airplay
        #expect(model.selectedChoices.count == 1)           // zmiana rodzaju nie kasuje zaznaczonych urządzeń
    }

    @Test func nameFragmentsAreAddedOnceAndOnlyForDeviceKinds() {
        for id in ["usb", "volume", "camera"] {
            let model = editor(id)
            model.addNamePattern("  Backup ")
            model.addNamePattern("Backup")
            model.addNamePattern("   ")
            #expect(model.selectedChoices == [NamedRef(id: "~Backup", name: "Nazwa zawiera „Backup”")], "\(id)")
            #expect(model.isNamePattern(model.selectedChoices[0]))
            #expect(model.choiceRows.first?.isMissing == false)
        }
        let other = editor("wifi")
        other.addNamePattern("Dom")
        #expect(other.selectedChoices.isEmpty)
    }

    @Test func loadFetchesOnlyWhatTheNewKindsNeed() async {
        for (id, calls) in [("audioOutput", Set(["shortcuts", "outputs"])), ("music", ["shortcuts"]), ("mouse", ["shortcuts"]),
                            ("capture", ["shortcuts"]), ("network", ["shortcuts"]), ("idle", ["shortcuts"]),
                            ("displayCount", ["shortcuts"]), ("pressure", ["shortcuts"]), ("activity", ["shortcuts"])] {
            let catalog = FakeCatalog()
            await editor(id, catalog: catalog).load()
            #expect(catalog.log.calls == calls, "\(id)")
        }
    }

    @Test func detailAndInputWordsOfTheNewKinds() {
        for id in ["activity", "mouse", "capture", "network", "idle"] { #expect(!editor(id).draft.kind.hasDetail, "\(id)") }
        for id in ["music", "displayCount", "audioOutput", "pressure"] { #expect(editor(id).draft.kind.hasDetail, "\(id)") }
        #expect(editor("pressure").inputWords == ["thresholdReached", "thresholdCleared"])
        #expect(editor("idle").inputWords == ["idle", "returned"])
        #expect(editor("mouse").inputWords == ["clicked"])
        #expect(editor("activity").inputWords == ["userAway", "userReturn", "spaceChanged", "screensSleep", "screensWake"])
        #expect(!editor("music").sampleDetail.isEmpty)
    }

    @Test func everyEventStillHasALabel() {
        for event in TriggerEvent.allCases { #expect(!event.label.isEmpty, "\(event)") }
    }
}

@MainActor @Suite struct SpeakEditorTests {
    private func editor(_ catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        var draft = Trigger.newDraft(kindID: "messageReceived", existingNames: [])!
        draft.kind = .messageReceived(MessageSpec(anySender: true))
        return TriggerEditorModel(draft: draft, existingNames: [], catalog: catalog, now: { Date() })
    }

    @Test func speakingStartsFromAMessageFriendlyTextAndCanBeClearedAgain() {
        let model = editor()
        model.setSpeak(model.defaultSpeak, scope: .all)
        #expect(model.action(.all)?.speak?.text == "Wiadomość od {item}: {detail}")
        #expect(model.validationErrors.isEmpty && model.missingActionWarning == nil)
        model.setSpeak(nil, scope: .all)
        #expect(model.action(.all) == nil)
    }

    @Test func voiceDeviceAndTextAreEditedInPlace() {
        let model = editor()
        model.setSpeak(model.defaultSpeak, scope: .all)
        model.setSpeakText("Hej {detail}", scope: .all)
        model.setSpeakVoice("Zosia", scope: .all)
        model.setSpeakDevice(NamedRef(id: "uid-1", name: "AirPods"), scope: .all)
        #expect(model.action(.all)?.speak == SpeakTemplate(text: "Hej {detail}", voice: "Zosia", device: NamedRef(id: "uid-1", name: "AirPods")))
        model.setSpeakVoice(nil, scope: .all)
        model.setSpeakDevice(nil, scope: .all)
        #expect(model.action(.all)?.speak == SpeakTemplate(text: "Hej {detail}"))
    }

    @Test func speakingKeepsTheOtherActionsOfTheSameScope() {
        let model = editor()
        model.setNotify(NotifyTemplate(title: "t", body: "b"), scope: .all)
        model.setSpeak(model.defaultSpeak, scope: .all)
        #expect(model.action(.all)?.notify != nil && model.action(.all)?.speak != nil)
        model.setSpeak(nil, scope: .all)
        #expect(model.action(.all)?.notify != nil && model.action(.all)?.speak == nil)
    }

    @Test func speechChoicesAreLoadedOnDemand() async {
        var catalog = FakeCatalog()
        catalog.voiceList = [NamedRef(id: "Zosia", name: "Zosia (pl_PL)")]
        catalog.audioOutputList = [NamedRef(id: "uid-1", name: "AirPods")]
        let model = editor(catalog)
        await model.loadSpeechChoices()
        #expect(model.speechVoices.map(\.id) == ["Zosia"] && model.speechOutputs.map(\.id) == ["uid-1"])
    }

    @Test func aChosenOutputThatIsNotPresentIsFlagged() async {
        let model = editor()
        model.setSpeak(model.defaultSpeak, scope: .all)
        model.setSpeakDevice(NamedRef(id: "uid-x", name: "Stare słuchawki"), scope: .all)
        await model.loadSpeechChoices()
        #expect(model.isSpeakDeviceMissing(scope: .all))
    }
}
