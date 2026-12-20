import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@MainActor @Suite struct Stage6EditorTests {
    private func editor(_ id: String, catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: catalog)
    }

    // MARK: zasoby

    @Test func resourceDraftAndMetricSwitchKeepALegalThreshold() {
        let model = editor("resource")
        #expect(model.draft.kind == .resource(ResourceSpec(metric: .freeDisk, threshold: 20)))
        model.setNumericText("500", for: .resourceThreshold)
        model.resourceMetric = .freeMemory                                       // 500 % nie istnieje
        #expect(model.draft.kind == .resource(ResourceSpec(metric: .freeMemory, threshold: 10)))
        model.setNumericText("15", for: .resourceThreshold)
        model.resourceMetric = .freeDisk                                         // 15 GB jest poprawne i zostaje
        #expect(model.draft.kind == .resource(ResourceSpec(metric: .freeDisk, threshold: 15)))
        #expect(editor("resource").validationErrors.isEmpty)
    }

    @Test func resourceThresholdOutOfRangeBlocksSaving() {
        let model = editor("resource")
        model.resourceMetric = .freeMemory
        model.setNumericText("100", for: .resourceThreshold)
        #expect(!model.validationErrors.isEmpty)
        model.setNumericText("abc", for: .resourceThreshold)
        #expect(!model.validationErrors.isEmpty)
        #expect(model.inputWords == ["thresholdReached", "thresholdCleared"])
        #expect(model.draft.kind.hasDetail)
    }

    // MARK: miejsce

    @Test func placeDraftIsInvalidUntilTheCenterIsSet() {
        let model = editor("place")
        #expect(!model.validationErrors.isEmpty)
        #expect(model.decimalText(.placeLatitude).isEmpty)
        #expect(model.inputWords == ["arrived", "left"])
        #expect(!model.draft.kind.hasDetail)
    }

    @Test func coordinatesAcceptCommaAndPointAndRejectGarbage() {
        let model = editor("place")
        model.setDecimalText("52,2297", for: .placeLatitude)
        model.setDecimalText("21.0122", for: .placeLongitude)
        #expect(model.placeRegion == PlaceRegion(latitude: 52.2297, longitude: 21.0122, radius: 200))
        #expect(model.validationErrors.isEmpty)

        model.setDecimalText("95", for: .placeLatitude)                           // poza zakresem: szkic zostaje, zapis zablokowany
        #expect(model.placeRegion.latitude == 52.2297)
        #expect(!model.validationErrors.isEmpty)
        model.setDecimalText("5x", for: .placeLatitude)
        #expect(!model.decimalProblems.isEmpty)
        #expect(model.hasChanges)
        model.setDecimalText("51,5", for: .placeLatitude)
        #expect(model.decimalProblems.isEmpty)
        #expect(model.placeRegion.latitude == 51.5)
    }

    @Test func radiusIsAnIntegerFieldWithLimits() {
        let model = editor("place")
        model.setDecimalText("52", for: .placeLatitude)
        model.setDecimalText("21", for: .placeLongitude)
        model.setNumericText("50", for: .placeRadius)
        #expect(!model.validationErrors.isEmpty)
        model.setNumericText("1000", for: .placeRadius)
        #expect(model.validationErrors.isEmpty)
        #expect(model.placeRegion.radius == 1000)
    }

    @Test func currentLocationFillsTheCenterFromTheCatalog() async {
        var catalog = FakeCatalog()
        catalog.coordinate = Coordinate(latitude: 50.06, longitude: 19.94)
        let model = editor("place", catalog: catalog)
        await model.load()
        #expect(model.hasKnownLocation)
        model.setDecimalText("junk", for: .placeLatitude)
        model.useCurrentLocation()
        #expect(model.placeRegion.latitude == 50.06 && model.placeRegion.longitude == 19.94)
        #expect(model.decimalProblems.isEmpty)                                      // przycisk czyści też błędny tekst
        #expect(model.validationErrors.isEmpty)
    }

    @Test func placeLoadAsksForLocationPermissionOnly() async {
        var catalog = FakeCatalog()
        catalog.denied = [.location]
        let model = editor("place", catalog: catalog)
        await model.load()
        #expect(model.deniedPermission == .location)
        #expect(catalog.log.calls == ["shortcuts", "coordinate"])
    }

    @Test func decimalInputRules() {
        #expect(DecimalInput.parse("", field: .placeLatitude) == .empty)
        #expect(DecimalInput.parse(" 52,5 ", field: .placeLatitude) == .value(52.5))
        #expect(DecimalInput.parse("−12.5", field: .placeLongitude) == .value(-12.5))
        #expect(DecimalInput.parse("1e2", field: .placeLatitude).isInvalid)
        #expect(DecimalInput.parse("nan", field: .placeLatitude).isInvalid)
        #expect(DecimalInput.parse("181", field: .placeLongitude).isInvalid)
        #expect(DecimalInput.parse("90", field: .placeLatitude) == .value(90))
    }

    // MARK: kategorie USB

    @Test func usbCategoriesAreToggledLikeAnyChoice() {
        let model = editor("usb")
        model.addUSBCategory(.mouse)
        model.addUSBCategory(.mouse)                                                // drugi raz nie dubluje
        #expect(model.selectedChoices.map(\.id) == ["@mouse"])
        #expect(model.isCategory(model.selectedChoices[0]))
        #expect(!model.isNamePattern(model.selectedChoices[0]))
        model.addUSBCategory(.keyboard)
        #expect(model.selectedChoices.map(\.id) == ["@mouse", "@keyboard"])
        editor("wifi").addUSBCategory(.mouse)                                       // tylko USB
        let other = editor("wifi")
        other.addUSBCategory(.mouse)
        #expect(other.selectedChoices.isEmpty)
    }

    @Test func everyCategoryHasAPolishTitle() {
        for category in UsbCategory.allCases { #expect(!TriggerEditorModel.usbCategoryTitle(category).isEmpty) }
    }

    @Test func newKindsAppearInTheCatalogOfTiles() {
        let ids = TriggerKindInfo.all.map(\.id)
        for id in ["resource", "place"] { #expect(ids.contains(id), "\(id)") }
        for id in ["resource", "place"] { #expect(Trigger.newDraft(kindID: id, existingNames: [])?.kind.typeName == id) }
    }
}

@MainActor @Suite struct Stage6MoreEditorTests {
    private func editor(_ id: String, catalog: FakeCatalog = FakeCatalog()) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: catalog)
    }

    @Test func fileContentFieldsWriteThroughAndGateSaving() {
        let model = editor("fileContent")
        #expect(!model.validationErrors.isEmpty)                                  // brak pliku i wzorca
        model.contentPath = "/tmp/app.log"
        model.contentValue = "ERROR"
        model.contentMode = .prefix
        #expect(model.draft.kind == .fileContent(path: "/tmp/app.log", pattern: TextPattern(mode: .prefix, value: "ERROR")))
        #expect(model.validationErrors.isEmpty)
        model.contentMode = .regex
        model.contentValue = "("
        #expect(!model.validationErrors.isEmpty)
        #expect(model.inputWords == ["matched", "unmatched"])
        #expect(!model.draft.kind.hasDetail)
    }

    @Test func bleDraftNeedsANameAndOffersSignalPresets() {
        let model = editor("bleNearby")
        #expect(!model.validationErrors.isEmpty)
        model.bleName = "Tag"
        #expect(model.validationErrors.isEmpty)
        model.bleSignal = -55
        #expect(model.draft.kind == .bleNearby(BLENearbyMatch(namePart: "Tag", minRSSI: -55, absentSeconds: 60)))
        model.setNumericText("5", for: .bleAbsent)
        #expect(!model.validationErrors.isEmpty)
        model.setNumericText("90", for: .bleAbsent)
        #expect(model.validationErrors.isEmpty)
        #expect(model.inputWords == ["inRange", "outOfRange"])
    }

    @Test func hand_writtenSignalOutsidePresetsShowsTheNearestWithoutRewritingTheDraft() {
        var draft = Trigger.newDraft(kindID: "bleNearby", existingNames: [])!
        draft.kind = .bleNearby(BLENearbyMatch(namePart: "x", minRSSI: -66, absentSeconds: 60))
        let model = TriggerEditorModel(draft: draft, existingNames: [], catalog: FakeCatalog())
        #expect(model.bleSignal == -70)
        #expect(model.draft.kind == .bleNearby(BLENearbyMatch(namePart: "x", minRSSI: -66, absentSeconds: 60)))
        #expect(!model.hasChanges)
    }

    @Test func bleLoadChecksBluetoothPermission() async {
        var catalog = FakeCatalog()
        catalog.denied = [.bluetooth]
        let model = editor("bleNearby", catalog: catalog)
        await model.load()
        #expect(model.deniedPermission == .bluetooth)
    }
}

@MainActor @Suite struct IntermezzoEditorTests {
    private func editor(_ id: String = "lan") -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: FakeCatalog())
    }

    @Test func commandCanBeTheOnlyActionAndCanBeRemoved() {
        let model = editor()
        #expect(model.missingActionWarning != nil)
        model.setIntermezzo(model.defaultIntermezzoCommand, scope: .all)
        #expect(model.draft.defaultAction == TriggerAction(intermezzo: "break/short"))
        #expect(model.missingActionWarning == nil)
        model.setIntermezzo(nil, scope: .all)
        #expect(model.draft.defaultAction == nil)                  // pusta akcja to brak akcji
    }

    @Test func choosingTimedEntriesKeepsAndValidatesTheTime() {
        let model = editor()
        model.setIntermezzo("break/short", scope: .all)
        model.chooseIntermezzoEntry("postpone/<czas>", scope: .all)
        #expect(model.intermezzoCommand(.all) == "postpone/10m")
        #expect(model.intermezzoEntry(.all)?.takesTime == true)
        model.setIntermezzoTime("2h", scope: .all)
        #expect(model.intermezzoCommand(.all) == "postpone/2h")
        #expect(model.validationErrors.isEmpty)
        model.chooseIntermezzoEntry("awake/for/<czas>", scope: .all)    // czas przechodzi na nowe polecenie
        #expect(model.intermezzoCommand(.all) == "awake/for/2h")
        model.setIntermezzoTime("abc", scope: .all)
        #expect(!model.validationErrors.isEmpty)
        model.chooseIntermezzoEntry("skip", scope: .all)
        #expect(model.intermezzoTime(.all).isEmpty)
        #expect(model.intermezzoCommand(.all) == "skip")
        #expect(model.validationErrors.isEmpty)
    }

    @Test func commandWorksPerEventAndSurvivesShortcutRelink() {
        let model = editor("intermezzo")
        model.setOwnAction(true, event: .breakBegan)
        model.setIntermezzo("pause", scope: .event(.breakBegan))
        model.setIntermezzo("resume", scope: .event(.breakFinished))
        #expect(model.draft.eventActions[.breakBegan]?.intermezzo == "pause")
        #expect(model.draft.eventActions[.breakFinished]?.intermezzo == "resume")
        model.relinkRenamedShortcuts()
        #expect(model.draft.eventActions[.breakBegan]?.intermezzo == "pause")
    }

    @Test func intermezzoKindDraftOffersAllEventsAndNoDetail() {
        let model = editor("intermezzo")
        #expect(Set(["breakBegan", "breakFinished", "awakeOn", "awakeOff", "meetingBegan", "breakSkipped", "vpnConnected"]).isSubset(of: Set(model.inputWords)))
        #expect(model.inputWords.count == 21)
        #expect(!model.draft.kind.hasDetail)
        #expect(model.validationErrors.isEmpty)
        #expect(TriggerKindInfo.all.contains { $0.id == "intermezzo" })
    }
}

@MainActor @Suite struct NearbyScanEditorTests {
    private func editor(_ catalog: FakeCatalog, kind: String = "bleNearby") -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: kind, existingNames: [])!, existingNames: [], catalog: catalog)
    }

    @Test func scanFillsTheListAndPickingAFoundDeviceSetsTheName() async {
        var catalog = FakeCatalog()
        catalog.nearby = .success([BLEFound(name: "Moj Tag", rssi: -55), BLEFound(name: "Zegarek", rssi: -70)])
        let model = editor(catalog)
        await model.scanNearbyBluetooth()
        #expect(model.nearbyFound.map(\.name) == ["Moj Tag", "Zegarek"])
        #expect(model.nearbyScanError == nil && !model.isScanningNearby)
        model.useNearbyDevice(model.nearbyFound[0])
        #expect(model.bleName == "Moj Tag")
        #expect(model.validationErrors.isEmpty)
    }

    @Test func scanFailureIsShownAndClearsTheOldList() async {
        var catalog = FakeCatalog()
        catalog.nearby = .success([BLEFound(name: "A", rssi: -50)])
        let model = editor(catalog)
        await model.scanNearbyBluetooth()
        var failing = FakeCatalog()
        failing.nearby = .failure(FakeCatalogError())
        let second = editor(failing)
        await second.scanNearbyBluetooth()
        #expect(second.nearbyFound.isEmpty)
        #expect(second.nearbyScanError != nil && !second.isScanningNearby)
    }

    @Test func scanOnlyMakesSenseForTheBleKind() async {
        let catalog = FakeCatalog()
        let other = editor(catalog, kind: "usb")
        await other.scanNearbyBluetooth()
        #expect(catalog.log.calls.isEmpty)
        #expect(other.nearbyFound.isEmpty)
    }
}

@MainActor @Suite struct PlaceMapEditorTests {
    private func editor() -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: "place", existingNames: [])!, existingNames: [], catalog: FakeCatalog())
    }

    @Test func tappingTheMapSetsTheCenterAndClearsStaleText() {
        let model = editor()
        model.setDecimalText("junk", for: .placeLatitude)
        model.setPlaceCenter(latitude: 52.2297, longitude: 21.0122)
        #expect(model.placeRegion == PlaceRegion(latitude: 52.2297, longitude: 21.0122, radius: 200))
        #expect(model.decimalProblems.isEmpty && model.validationErrors.isEmpty)
        #expect(model.decimalText(.placeLatitude) == "52.2297")
    }

    @Test func coordinatesOutsideTheRangeAreNormalised() {
        let model = editor()
        model.setPlaceCenter(latitude: 95, longitude: 190)                        // mapa zawija długość, szerokość się ucina
        #expect(model.placeRegion.latitude == 90 && model.placeRegion.longitude == -170)
        model.setPlaceCenter(latitude: -10, longitude: -190)
        #expect(model.placeRegion.longitude == 170)
        model.setPlaceCenter(latitude: 10, longitude: 540)
        #expect(model.placeRegion.longitude == 180 || model.placeRegion.longitude == -180)
    }

    @Test func nullIslandAndNonFiniteInputAreIgnored() {
        let model = editor()
        model.setPlaceCenter(latitude: 50, longitude: 20)
        model.setPlaceCenter(latitude: 0, longitude: 0)
        model.setPlaceCenter(latitude: .nan, longitude: 1)
        model.setPlaceCenter(latitude: 1, longitude: .infinity)
        #expect(model.placeRegion.latitude == 50 && model.placeRegion.longitude == 20)
        let other = TriggerEditorModel(draft: Trigger.newDraft(kindID: "usb", existingNames: [])!, existingNames: [], catalog: FakeCatalog())
        other.setPlaceCenter(latitude: 50, longitude: 20)                       // inny rodzaj: bez skutku
        #expect(other.draft.kind == .usb(devices: []))
    }
}

@MainActor @Suite struct ReviewFixEditorTests {
    private func editor(_ id: String) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger.newDraft(kindID: id, existingNames: [])!, existingNames: [], catalog: FakeCatalog())
    }

    @Test func anEmptyCoordinateNextToAFilledOneIsAnErrorNotAZero() {
        let model = editor("place")
        model.setDecimalText("52,23", for: .placeLatitude)
        model.setDecimalText("", for: .placeLongitude)
        #expect(model.validationErrors.contains { $0.contains("Długość geograficzna") && $0.contains("puste") })
        model.setDecimalText("21", for: .placeLongitude)
        #expect(model.validationErrors.isEmpty)
        model.setDecimalText("", for: .placeLatitude)
        #expect(model.validationErrors.contains { $0.contains("Szerokość geograficzna") && $0.contains("puste") })
    }

    @Test func decimalTextIsNeverExponential() {
        #expect(DecimalInput.text(0.00001) == "0.00001")
        #expect(DecimalInput.text(52.2297) == "52.2297")
        #expect(DecimalInput.text(-0.0) == "0")
        #expect(DecimalInput.text(21.0) == "21")
        #expect(DecimalInput.parse(DecimalInput.text(0.000012), field: .placeLatitude) != .invalid(""))
        #expect(!DecimalInput.parse(DecimalInput.text(1e-5), field: .placeLatitude).isInvalid)
    }

    @Test func theTimeFieldCannotBreakTheCommandPath() {
        let model = editor("lan")
        model.setIntermezzo("break/short", scope: .all)
        model.chooseIntermezzoEntry("postpone/<czas>", scope: .all)
        model.setIntermezzoTime("1/", scope: .all)
        #expect(model.intermezzoCommand(.all) == "postpone/1")
        #expect(model.intermezzoEntry(.all)?.takesTime == true)       // pole czasu nie znika, wybór nadal działa
        model.setIntermezzoTime("../x", scope: .all)
        #expect(model.intermezzoCommand(.all) == "postpone/")         // żaden znak nie jest znakiem czasu: puste pole...
        #expect(!model.validationErrors.isEmpty)                      // ...więc zapis jest zablokowany, a nie złamany
    }
}

@MainActor @Suite struct NearbyScanHintTests {
    @Test func anEmptyScanIsRememberedSoTheFormCanExplainIt() async {
        let model = TriggerEditorModel(draft: Trigger.newDraft(kindID: "bleNearby", existingNames: [])!, existingNames: [], catalog: FakeCatalog())
        #expect(!model.hasScannedNearby)
        await model.scanNearbyBluetooth()
        #expect(model.hasScannedNearby && model.nearbyFound.isEmpty && model.nearbyScanError == nil)
    }
}
