import Foundation
import Testing
import AutoMateCore
import AutoMateSources
@testable import AutoMateTriggers

private typealias Snapshot = [StateKey: StateValue]

private func trigger(_ kind: TriggerKind, _ events: Set<TriggerEvent>) -> Trigger {
    Trigger(name: "t", kind: kind, events: events, defaultAction: TriggerAction(shortcut: ShortcutRef(name: "S")))
}

private func fires(_ t: Trigger, _ old: Snapshot, _ new: Snapshot) -> [String] {
    TriggerDetector.fires(for: t, old: old, new: new).map { "\($0.event.rawValue):\($0.itemID):\($0.detail ?? "-")" }
}

@Suite struct ResourceTriggerTests {
    private let disk = trigger(.resource(ResourceSpec(metric: .freeDisk, threshold: 20)), [.thresholdReached, .thresholdCleared])

    @Test func diskFiresWhenFallingBelowAndWhenRecovering() {
        let key = SystemResourceProvider.diskKey
        #expect(fires(disk, [key: .int(25)], [key: .int(19)]) == ["thresholdReached:resource:19"])
        #expect(fires(disk, [key: .int(19)], [key: .int(20)]) == ["thresholdCleared:resource:20"])
        #expect(fires(disk, [key: .int(25)], [key: .int(21)]).isEmpty)
        #expect(fires(disk, [key: .int(10)], [key: .int(5)]).isEmpty)
    }

    @Test func missingKeyOnEitherSideFiresNothing() {
        let key = SystemResourceProvider.diskKey
        #expect(fires(disk, [:], [key: .int(1)]).isEmpty)
        #expect(fires(disk, [key: .int(1)], [:]).isEmpty)
    }

    @Test func memoryUsesItsOwnKeyAndDemandsOnlyIt() {
        let memory = trigger(.resource(ResourceSpec(metric: .freeMemory, threshold: 10)), [.thresholdReached])
        #expect(memory.demandedKeys == [SystemResourceProvider.memoryKey])
        #expect(disk.demandedKeys == [SystemResourceProvider.diskKey])
        #expect(memory.sourceIDs == ["resource"])
        let key = SystemResourceProvider.memoryKey
        #expect(fires(memory, [key: .int(12)], [key: .int(9)]) == ["thresholdReached:resource:9"])
    }

    @Test func limitsDependOnTheMetric() {
        func problems(_ spec: ResourceSpec) -> [String] {
            TriggerValidation.problems(trigger(.resource(spec), [.thresholdReached]), existingNames: [])
        }
        #expect(problems(ResourceSpec(metric: .freeMemory, threshold: 10)).isEmpty)
        #expect(!problems(ResourceSpec(metric: .freeMemory, threshold: 100)).isEmpty)
        #expect(!problems(ResourceSpec(metric: .freeMemory, threshold: 0)).isEmpty)
        #expect(problems(ResourceSpec(metric: .freeDisk, threshold: 500)).isEmpty)
        #expect(!problems(ResourceSpec(metric: .freeDisk, threshold: 100_001)).isEmpty)
    }

    @Test func roundTripsThroughTheFileAndRejectsBadInput() throws {
        let t = trigger(.resource(ResourceSpec(metric: .freeDisk, threshold: 50)), [.thresholdReached, .thresholdCleared])
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
        func parse(_ section: String) -> Bool {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000002
                name: "T"
                type: resource
                resource: \(section)
                events: [thresholdReached]
            """
            return (try? TriggerFile.parse(yaml: yaml)) != nil
        }
        #expect(parse("{metric: freeMemory, threshold: 10}"))
        #expect(!parse("{metric: freeMemory, threshold: 100}"))
        #expect(!parse("{metric: cpu, threshold: 10}"))
        #expect(!parse("{metric: freeDisk}"))
    }
}

@Suite struct PlaceTriggerTests {
    // Wartość zapamiętana, nie właściwość obliczana: każdy `Trigger` dostaje nowe UUID, a testy porównują ten sam.
    private let place = trigger(.place(PlaceRegion(latitude: 52.2297, longitude: 21.0122, radius: 250)), [.arrived, .left])

    @Test func arrivedAndLeftFollowTheInsideFlag() {
        let key = PlaceSource.key(place.staticSourceName!)
        #expect(fires(place, [key: .bool(false)], [key: .bool(true)]) == ["arrived:place:-"])
        #expect(fires(place, [key: .bool(true)], [key: .bool(false)]) == ["left:place:-"])
        #expect(fires(place, [key: .bool(true)], [key: .bool(true)]).isEmpty)
    }

    @Test func firstDeterminationAndMissingKeyFireNothing() {
        let key = PlaceSource.key(place.staticSourceName!)
        #expect(fires(place, [:], [key: .bool(true)]).isEmpty)
        #expect(fires(place, [key: .bool(true)], [:]).isEmpty)
    }

    @Test func isAStaticSourceKeyedByTriggerAndChangesSignatureWithTheRegion() {
        let t = place
        #expect(t.demandedKeys == [PlaceSource.key(t.staticSourceName!)])
        #expect(t.sourceIDs == ["place"])
        var moved = t
        moved.kind = .place(PlaceRegion(latitude: 52.3, longitude: 21.0122, radius: 250))
        #expect(t.staticSourceSignature != moved.staticSourceSignature)
        var renamed = t
        renamed.name = "Inna nazwa"
        #expect(t.staticSourceSignature == renamed.staticSourceSignature)
    }

    @Test func roundTripsAndValidates() throws {
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([place])) == [place])
        #expect(TriggerValidation.problems(place, existingNames: []).isEmpty)
        let unset = trigger(.place(PlaceRegion(latitude: 0, longitude: 0, radius: 200)), [.arrived])
        #expect(!TriggerValidation.problems(unset, existingNames: []).isEmpty)
    }

    @Test func parserAcceptsIntegerCoordinatesAndRejectsBadValues() {
        func parse(_ section: String) -> Bool {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000003
                name: "T"
                type: place
                place: \(section)
                events: [arrived]
            """
            return (try? TriggerFile.parse(yaml: yaml)) != nil
        }
        #expect(parse("{latitude: 52, longitude: 21, radius: 200}"))
        #expect(parse("{latitude: -33.86, longitude: 151.2, radius: 500}"))
        #expect(!parse("{latitude: 95, longitude: 21, radius: 200}"))
        #expect(!parse("{latitude: 52, longitude: 21, radius: 10}"))
        #expect(!parse("{latitude: 52, longitude: 21}"))
        #expect(!parse("{latitude: abc, longitude: 21, radius: 200}"))
        #expect(!parse("{latitude: 52, longitude: 21, radius: 200, name: x}"))
    }

    @Test func eventsMustMatchTheKind() {
        #expect(place.allowedEvents == [.arrived, .left])
    }
}

@Suite struct FileContentTriggerTests {
    private let t = trigger(
        .fileContent(path: "/tmp/app.log", pattern: TextPattern(mode: .regex, value: "ERR(OR)?")), [.matched, .unmatched])

    @Test func matchedAndUnmatchedFollowTheFlag() {
        let key = FileContentSource.key(t.staticSourceName!)
        #expect(fires(t, [key: .bool(false)], [key: .bool(true)]) == ["matched:file:-"])
        #expect(fires(t, [key: .bool(true)], [key: .bool(false)]) == ["unmatched:file:-"])
        #expect(fires(t, [:], [key: .bool(true)]).isEmpty)
    }

    @Test func compilationAndSignatureCoverPathAndPattern() {
        #expect(t.demandedKeys == [FileContentSource.key(t.staticSourceName!)])
        #expect(t.sourceIDs == ["filecontent"])
        var other = t
        other.kind = .fileContent(path: "/tmp/app.log", pattern: TextPattern(mode: .contains, value: "ERR(OR)?"))
        #expect(t.staticSourceSignature != other.staticSourceSignature)
    }

    @Test func textPatternMatchesAllModesCaseInsensitively() {
        #expect(TextPattern(mode: .contains, value: "err").matches("An ERROR"))
        #expect(TextPattern(mode: .prefix, value: "an").matches("An ERROR"))
        #expect(!TextPattern(mode: .prefix, value: "error").matches("An ERROR"))
        #expect(TextPattern(mode: .equals, value: "an error").matches("An ERROR"))
        #expect(TextPattern(mode: .regex, value: "^an\\s+e").matches("An ERROR"))
    }

    @Test func validationAndFileRoundTrip() throws {
        #expect(TriggerValidation.problems(t, existingNames: []).isEmpty)
        func problems(_ path: String, _ pattern: TextPattern) -> [String] {
            TriggerValidation.problems(trigger(.fileContent(path: path, pattern: pattern), [.matched]), existingNames: [])
        }
        #expect(!problems("relatywna", TextPattern(mode: .contains, value: "x")).isEmpty)
        #expect(!problems("/tmp/x", TextPattern(mode: .contains, value: "")).isEmpty)
        #expect(!problems("/tmp/x", TextPattern(mode: .regex, value: "(")).isEmpty)
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
    }

    @Test func parserRejectsBadSections() {
        func parse(_ section: String) -> Bool {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000004
                name: "T"
                type: fileContent
                fileContent: \(section)
                events: [matched]
            """
            return (try? TriggerFile.parse(yaml: yaml)) != nil
        }
        #expect(parse("{path: \"/tmp/a\", pattern: {mode: contains, value: x}}"))
        #expect(!parse("{path: \"tmp/a\", pattern: {mode: contains, value: x}}"))
        #expect(!parse("{path: \"/tmp/a\", pattern: {mode: contains, value: \"\"}}"))
        #expect(!parse("{path: \"/tmp/a\", pattern: {mode: regex, value: \"(\"}}"))
        #expect(!parse("{path: \"/tmp/a\"}"))
    }
}

@Suite struct BLENearbyTriggerTests {
    private let t = trigger(.bleNearby(BLENearbyMatch(namePart: "Tag", minRSSI: -60, absentSeconds: 120)), [.inRange, .outOfRange])

    @Test func inRangeAndOutOfRangeFollowTheFlag() {
        let key = BLENearbySource.key(t.staticSourceName!)
        #expect(fires(t, [key: .bool(false)], [key: .bool(true)]) == ["inRange:ble:-"])
        #expect(fires(t, [key: .bool(true)], [key: .bool(false)]) == ["outOfRange:ble:-"])
        #expect(fires(t, [:], [key: .bool(true)]).isEmpty)
        #expect(t.demandedKeys == [key])
        #expect(t.sourceIDs == ["ble"])
    }

    @Test func roundTripsValidatesAndSwapsTheSourceOnChange() throws {
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
        #expect(TriggerValidation.problems(t, existingNames: []).isEmpty)
        var other = t
        other.kind = .bleNearby(BLENearbyMatch(namePart: "Tag", minRSSI: -70, absentSeconds: 120))
        #expect(t.staticSourceSignature != other.staticSourceSignature)
        other.kind = .bleNearby(BLENearbyMatch(namePart: "", minRSSI: -70, absentSeconds: 120))
        #expect(!TriggerValidation.problems(other, existingNames: []).isEmpty)
    }

    @Test func parserRejectsOutOfRangeValues() {
        func parse(_ section: String) -> Bool {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000005
                name: "T"
                type: bleNearby
                bleNearby: \(section)
                events: [inRange]
            """
            return (try? TriggerFile.parse(yaml: yaml)) != nil
        }
        #expect(parse("{name: Tag, min_rssi: -70, absent_after: 60s}"))
        #expect(parse("{name: Tag}"))
        #expect(!parse("{name: Tag, min_rssi: -10}"))
        #expect(!parse("{name: \"\", min_rssi: -70}"))
        #expect(!parse("{name: Tag, absent_after: 5s}"))
    }
}

@Suite struct IntermezzoTriggerTests {
    private let t = trigger(.intermezzo, [.breakBegan, .breakFinished, .awakeOn, .awakeOff])

    @Test func breakAndAwakeFlipIndependently() {
        let b = IntermezzoSource.breakKey, a = IntermezzoSource.awakeKey
        let idle: Snapshot = [b: .bool(false), a: .bool(false)]
        #expect(fires(t, idle, [b: .bool(true), a: .bool(false)]) == ["breakBegan:break:-"])
        #expect(fires(t, [b: .bool(true), a: .bool(false)], idle) == ["breakFinished:break:-"])
        #expect(fires(t, idle, [b: .bool(false), a: .bool(true)]) == ["awakeOn:awake:-"])
        #expect(fires(t, [b: .bool(true), a: .bool(true)], [b: .bool(true), a: .bool(false)]) == ["awakeOff:awake:-"])
        #expect(fires(t, [:], [b: .bool(true), a: .bool(true)]).isEmpty)           // źródło dopiero wystartowało
        // każdy klucz, który czyta detektor, musi być żądany: silnik ocenia wyzwalacz tylko przy zmianie żądanego klucza
        #expect(t.demandedKeys == [b, a, IntermezzoKeys.meeting, IntermezzoKeys.workZone, IntermezzoKeys.focus, IntermezzoKeys.away,
                                   IntermezzoKeys.screenLocked, IntermezzoKeys.vpn, IntermezzoKeys.timer, IntermezzoKeys.breaksCompleted,
                                   IntermezzoKeys.breaksSkipped, IntermezzoKeys.breaksPostponed])
        #expect(t.sourceIDs == ["intermezzo"])
    }

    @Test func selectedEventsFilterTheFires() {
        let onlyBreak = trigger(.intermezzo, [.breakBegan])
        let b = IntermezzoSource.breakKey, a = IntermezzoSource.awakeKey
        #expect(fires(onlyBreak, [b: .bool(false), a: .bool(false)], [b: .bool(true), a: .bool(true)]) == ["breakBegan:break:-"])
    }

    @Test func kindRoundTripsAsParameterlessAndRejectsParameters() throws {
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([t])) == [t])
        let yaml = """
        version: 1
        triggers:
          - id: 5F2C0000-0000-0000-0000-000000000006
            name: "T"
            type: intermezzo
            intermezzo: {x: 1}
            events: [breakBegan]
        """
        #expect((try? TriggerFile.parse(yaml: yaml)) == nil)
    }

    @Test func intermezzoActionRoundTripsAndIsValidated() throws {
        var withAction = t
        withAction.defaultAction = TriggerAction(shortcut: ShortcutRef(name: "S"), intermezzo: "postpone/10m")
        withAction.eventActions[.awakeOn] = TriggerAction(intermezzo: "light/off")
        #expect(try TriggerFile.parse(yaml: TriggerFile.encode([withAction])) == [withAction])
        #expect(TriggerValidation.problems(withAction, existingNames: []).isEmpty)

        var onlyCommand = t
        onlyCommand.defaultAction = TriggerAction(intermezzo: "skip")
        #expect(TriggerValidation.problems(onlyCommand, existingNames: []).isEmpty)       // sama komenda to pełnoprawna akcja
        onlyCommand.defaultAction = TriggerAction(intermezzo: "debug/flag")
        #expect(!TriggerValidation.problems(onlyCommand, existingNames: []).isEmpty)
        onlyCommand.defaultAction = TriggerAction()
        #expect(!TriggerValidation.problems(onlyCommand, existingNames: []).isEmpty)
    }

    @Test func fileRejectsUnknownCommandsAndStillAcceptsOldActions() {
        func parse(_ action: String) -> Bool {
            let yaml = """
            version: 1
            triggers:
              - id: 5F2C0000-0000-0000-0000-000000000007
                name: "T"
                type: lan
                lan: {}
                events: [connected]
                actions:
                  default:
                    \(action)
            """
            return (try? TriggerFile.parse(yaml: yaml)) != nil
        }
        #expect(parse("intermezzo: \"break/short\""))
        #expect(parse("shortcut: {name: \"S\"}"))
        #expect(!parse("intermezzo: \"settings/sync\""))
        #expect(!parse("intermezzo: 5"))
        #expect(!parse("intermezzo: \"awake/for/xyz\""))
    }
}

@Suite struct UsbMultiCategoryDetectorTests {
    @Test func aCompositeMouseMatchesAMouseTriggerWhateverTheInterfaceOrder() {
        let t = trigger(.usb(devices: [NamedRef(id: "@mouse", name: "Kategoria: Mysz")]), [.connected])
        let key: StateKey = "usb.devices"
        let new: Snapshot = [key: .set(["1:2\tMysz BT 3\tkeyboard,mouse", "3:4\tKlawa\tkeyboard"])]
        #expect(fires(t, [key: .set([])], new) == ["connected:1:2:Mysz BT 3"])
    }

    @Test func categoryNamesAreMatchedWholeNotAsSubstrings() {
        let t = trigger(.usb(devices: [NamedRef(id: "@mouse", name: "")]), [.connected])
        let key: StateKey = "usb.devices"
        #expect(fires(t, [key: .set([])], [key: .set(["1:2\tX\tmousepad"])]).isEmpty)
    }
}
