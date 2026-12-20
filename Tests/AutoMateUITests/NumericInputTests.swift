import AutoMateTriggers
import Foundation
import Testing

@testable import AutoMateUI

@Suite struct NumericInputTests {
    @Test func acceptsPlainIntegers() {
        #expect(NumericInput.parse("30", field: .cooldown) == .value(30))
        #expect(NumericInput.parse(" 30 ", field: .cooldown) == .value(30))
        #expect(NumericInput.parse("007", field: .appDelay) == .value(7))
    }

    @Test func emptyMeansNoValue() {
        #expect(NumericInput.parse("", field: .cooldown) == .empty)
        #expect(NumericInput.parse("   ", field: .batteryThreshold) == .empty)
    }

    @Test func negativeOnlyForOffsets() {
        #expect(NumericInput.parse("-5", field: .startOffset) == .value(-5))
        #expect(NumericInput.parse("−5", field: .endOffset) == .value(-5), "minus typograficzny")
        #expect(NumericInput.parse("-5", field: .cooldown).isInvalid)
        #expect(NumericInput.parse("-5", field: .appDelay).isInvalid)
        #expect(NumericInput.parse("-5", field: .batteryThreshold).isInvalid)
    }

    @Test func rejectsTextAndFractionsIncludingPolishComma() {
        for text in ["abc", "1,5", "1.5", "5,0", "5s", "1 000", "-", "--5"] {
            #expect(NumericInput.parse(text, field: .startOffset).isInvalid, "\(text)")
        }
    }

    @Test func rejectsValuesThatWouldOverflowDuration() {
        #expect(NumericInput.parse("99999999999999999999", field: .cooldown).isInvalid)
        #expect(NumericInput.parse("999999999999999999", field: .startOffset).isInvalid)
        #expect(NumericInput.parse("2592000", field: .cooldown) == .value(2_592_000), "granica: 30 dni")
        #expect(NumericInput.parse("2592001", field: .cooldown).isInvalid)
        #expect(NumericInput.parse("-43200", field: .startOffset) == .value(-43_200))
        #expect(NumericInput.parse("-43201", field: .startOffset).isInvalid)
    }
}

/// Formularz pokazuje to, co zapisze: każde naciśnięcie klawisza trafia od razu do szkicu.
@MainActor @Suite struct TriggerEditorNumericFieldsTests {
    private func editor(_ kind: TriggerKind) -> TriggerEditorModel {
        TriggerEditorModel(draft: Trigger(name: "T", kind: kind, events: kind.allowedEvents), existingNames: [], catalog: FakeCatalog())
    }

    /// Bez zdarzeń baterii, które wymagają progu.
    private var power: TriggerEditorModel {
        TriggerEditorModel(
            draft: Trigger(name: "T", kind: .power(batteryThreshold: nil), events: [.acAdapterConnected]),
            existingNames: [], catalog: FakeCatalog())
    }

    @Test func typingUpdatesDraftWithoutCommit() {
        let model = power
        model.setNumericText("3", for: .cooldown)
        #expect(model.draft.cooldown == .seconds(3))
        model.setNumericText("30", for: .cooldown)
        #expect(model.draft.cooldown == .seconds(30))
        #expect(model.hasChanges)
        #expect(model.numericText(.cooldown) == "30")
    }

    @Test func textStartsFromDraft() {
        var trigger = Trigger(name: "T", kind: .calendar(CalendarTriggerSpec(calendars: [], startOffset: .seconds(-300))), events: [.started])
        trigger.cooldown = .seconds(15)
        let model = TriggerEditorModel(draft: trigger, existingNames: [], catalog: FakeCatalog())
        #expect(model.numericText(.cooldown) == "15")
        #expect(model.numericText(.startOffset) == "-5")
        #expect(model.numericText(.endOffset) == "0")
    }

    @Test func invalidTextBlocksSavingKeepsTextAndCountsAsChange() {
        let model = power
        model.setNumericText("12", for: .cooldown)
        model.setNumericText("12a", for: .cooldown)
        #expect(model.numericText(.cooldown) == "12a")
        #expect(model.validationErrors.contains { $0.contains("Minimalny odstęp") })
        #expect(model.hasChanges)
        #expect(model.runnableEvents.isEmpty)

        model.setNumericText("12", for: .cooldown)
        #expect(model.validationErrors.isEmpty)
        #expect(model.draft.cooldown == .seconds(12))
    }

    @Test func invalidTextOnlyStillCountsAsChange() {
        let model = power
        model.setNumericText("x", for: .cooldown)
        #expect(model.draft.cooldown == .zero)
        #expect(model.hasChanges)
        #expect(!model.validationErrors.isEmpty)
    }

    @Test func emptyCooldownIsZero() {
        let model = power
        model.setNumericText("30", for: .cooldown)
        model.setNumericText("", for: .cooldown)
        #expect(model.draft.cooldown == .zero)
        #expect(model.validationErrors.isEmpty)
        #expect(model.numericText(.cooldown) == "")
    }

    @Test func offsetsWriteMinutesAndNegative() {
        let model = editor(.calendar(CalendarTriggerSpec(calendars: [NamedRef(id: "c", name: "C")])))
        model.setNumericText("-5", for: .startOffset)
        model.setNumericText("10", for: .endOffset)
        guard case .calendar(let spec) = model.draft.kind else { Issue.record("rodzaj"); return }
        #expect(spec.startOffset == .seconds(-300))
        #expect(spec.endOffset == .seconds(600))
    }

    @Test func appDelayWritesSeconds() {
        let model = editor(.app(apps: [NamedRef(id: "a", name: "A")], delay: .zero))
        model.setNumericText("3", for: .appDelay)
        #expect(model.draft.kind == .app(apps: [NamedRef(id: "a", name: "A")], delay: .seconds(3)))
    }

    @Test func batteryThresholdEmptyIsNoneAndRangeIsValidated() {
        let model = power
        model.draft.events = [.batteryBelow]
        model.setNumericText("20", for: .batteryThreshold)
        #expect(model.draft.kind == .power(batteryThreshold: 20))
        #expect(model.validationErrors.isEmpty)
        model.setNumericText("150", for: .batteryThreshold)
        #expect(!model.validationErrors.isEmpty)
        model.setNumericText("", for: .batteryThreshold)
        #expect(model.draft.kind == .power(batteryThreshold: nil))
        #expect(!model.validationErrors.isEmpty, "zdarzenie baterii wymaga progu")
    }

    @Test func savedDraftReceivesTypedValueWithoutCommit() {
        // Antycel specu: zapis musi zawierać to, co widać w polu, także bez Return.
        let list = TriggerListModel(triggers: [], save: { _ in })
        let model = power
        model.draft.defaultAction = TriggerAction(notify: NotifyTemplate(title: "t", body: "b"))
        model.setNumericText("45", for: .cooldown)
        try? list.upsert(model.normalizedDraft)
        #expect(list.triggers.first?.cooldown == .seconds(45))
    }

    // MARK: osobne akcje zdarzeń

    @Test func uncheckedEventWithOwnActionStaysVisible() {
        let model = editor(.vpn(services: [NamedRef(id: "v", name: "V")]))
        model.setOwnAction(true, event: .disconnected)
        model.draft.events = [.connected]
        #expect(model.ownActionEvents == [.connected, .disconnected])
        #expect(!model.validationErrors.isEmpty, "pusta osobna akcja blokuje zapis, więc jej wiersz musi być widoczny")
        model.setOwnAction(false, event: .disconnected)
        #expect(model.ownActionEvents == [.connected])
        #expect(model.validationErrors.isEmpty)
    }

    // MARK: po zapisie nowego

    @Test func newTriggerStopsBeingNewAfterSave() {
        let model = TriggerEditorModel(
            draft: Trigger(name: "T", kind: .power(batteryThreshold: nil), events: [.acAdapterConnected]),
            existingNames: [], catalog: FakeCatalog(), isNew: true)
        #expect(model.isNew)
        model.markSaved()
        #expect(!model.isNew)
    }
}
