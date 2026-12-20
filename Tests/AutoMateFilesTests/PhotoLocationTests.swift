import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AutoMateFiles

@Suite struct PhotoLocationTests {
    private let warsaw = GPSCoordinate(latitude: 52.2297, longitude: 21.0122)
    private let krakow = GPSCoordinate(latitude: 50.0647, longitude: 19.9450)

    @Test func distancesAreRightToWithinHalfAPercent() {
        #expect(abs(warsaw.distance(to: krakow) - 252_000) < 3_000)                              // Warszawa–Kraków ≈ 252 km
        #expect(warsaw.distance(to: warsaw) < 0.001)
        #expect(abs(GPSCoordinate(latitude: 0, longitude: 179.9).distance(to: GPSCoordinate(latitude: 0, longitude: -179.9)) - 22_240) < 200)   // przez linię zmiany daty
    }

    @Test func refsGiveTheSignAndNoFixIsRejected() {
        let c = EXIFGPS.coordinate(latitude: 33.8688, latitudeRef: "S", longitude: 151.2093, longitudeRef: "E")
        #expect(c == GPSCoordinate(latitude: -33.8688, longitude: 151.2093))
        #expect(EXIFGPS.coordinate(latitude: 40.7, latitudeRef: "N", longitude: 74.0, longitudeRef: "W")?.longitude == -74.0)
        #expect(EXIFGPS.coordinate(latitude: 0, latitudeRef: "N", longitude: 0, longitudeRef: "E") == nil)
        #expect(EXIFGPS.coordinate(latitude: 95, latitudeRef: "N", longitude: 10, longitudeRef: "E") == nil && EXIFGPS.coordinate(latitude: nil, latitudeRef: nil, longitude: 1, longitudeRef: "E") == nil)
    }

    private func jpeg(at path: String, gps: (Double, String, Double, String)?) throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let gps {
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: gps.0, kCGImagePropertyGPSLatitudeRef: gps.1,
                                                    kCGImagePropertyGPSLongitude: gps.2, kCGImagePropertyGPSLongitudeRef: gps.3] as [CFString: Any]
        }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func aRealJPEGWithGPSIsReadAndMovedByRadius() throws {
        let box = try FSBox(); defer { box.cleanup() }
        try FileManager.default.createDirectory(atPath: box.path("in"), withIntermediateDirectories: true)
        try jpeg(at: box.path("in/warszawa.jpg"), gps: (52.2297, "N", 21.0122, "E"))
        try jpeg(at: box.path("in/krakow.jpg"), gps: (50.0647, "N", 19.9450, "E"))
        try jpeg(at: box.path("in/bez.jpg"), gps: nil)
        let read = try SystemFileAttributes().read(path: box.path("in/warszawa.jpg"))
        #expect(read.gps.map { abs($0.latitude - 52.2297) < 0.0001 && abs($0.longitude - 21.0122) < 0.0001 } == true)
        let rule = FileRule(name: "Warszawa", conditions: .leaf(Condition(.gpsLocation, .withinRadius, .location(latitude: 52.23, longitude: 21.01, radiusMeters: 30_000))),
                            actions: [.move(destination: FilePattern(box.path("out/Warszawa")), conflict: .number)])
        let processor = FileRuleProcessor(operations: FSBoxOperations(trashFolder: box.path("kosz")), history: try FileHistoryStore(path: ":memory:"))
        let folder = WatchedFolder(path: box.path("in"), previewOnly: false, rules: [rule])
        for name in ["warszawa.jpg", "krakow.jpg", "bez.jpg"] {
            var reserved = Set<String>()
            _ = processor.process(path: box.path("in/" + name), in: folder, dryRun: false, reserved: &reserved)
        }
        #expect(box.exists("out/Warszawa/warszawa.jpg") && box.exists("in/krakow.jpg") && box.exists("in/bez.jpg"))
    }

    @Test func aPhotoWithoutGPSIsUnknownNotOutsideTheRadiusButIsEmptyForTheEmptyOperator() {
        let within = Condition(.gpsLocation, .withinRadius, .location(latitude: 52.23, longitude: 21.01, radiusMeters: 1000))
        let image = FileSnapshot(path: "/x/a.jpg", contentTypes: ["public.jpeg", "public.image"])
        let e = ConditionEvaluator()
        #expect(!e.matches(.leaf(within), for: image, context: EvaluationContext()))
        var negated = within; negated.negated = true
        #expect(!e.matches(.leaf(negated), for: image, context: EvaluationContext()))              // „poza promieniem” nie łapie zdjęć bez lokalizacji
        #expect(e.matches(.leaf(Condition(.gpsLocation, .isEmpty)), for: image, context: EvaluationContext()))
        #expect(!e.matches(.leaf(Condition(.gpsLocation, .isEmpty)), for: FileSnapshot(path: "/x/a.txt"), context: EvaluationContext()))   // nie-obraz: nieznane
    }

    @Test func tokensYamlAndValidation() throws {
        var s = FileSnapshot(path: "/x/a.jpg"); s.gps = krakow
        #expect(try PatternRenderer().render(FilePattern("{gps.lat}_{gps.lon}"), for: s, now: Date()) == "50.06_19.95")
        #expect(throws: PatternRenderError.self) { try PatternRenderer().render(FilePattern("{gps.lat}"), for: FileSnapshot(path: "/x/b.jpg"), now: Date()) }
        let rule = FileRule(name: "R", conditions: .leaf(Condition(.gpsLocation, .withinRadius, .location(latitude: 50.06, longitude: 19.94, radiusMeters: 15_000))), actions: [.trash])
        #expect(try FileRuleFile.parse(yaml: FileRuleFile.encode(FileRuleSet(folders: [WatchedFolder(path: "/tmp/x", rules: [rule])]))).folders[0].rules[0] == rule)
        #expect(RuleSchema.problem(for: Condition(.gpsLocation, .withinRadius, .location(latitude: 91, longitude: 0, radiusMeters: 10))) != nil)
        #expect(RuleSchema.problem(for: Condition(.gpsLocation, .withinRadius, .location(latitude: 0, longitude: 0, radiusMeters: 10))) != nil)
        #expect(RuleSchema.problem(for: Condition(.gpsLocation, .withinRadius, .location(latitude: 50, longitude: 19, radiusMeters: 0))) != nil)
    }
}

private struct FakeNamer: PlaceNaming {
    var result: PlaceLookup
    func lookup(_ coordinate: GPSCoordinate) -> PlaceLookup { result }
}

@Suite struct PlaceNameTests {
    private func process(_ rules: [FileRule], namer: FakeNamer) throws -> (RuleRunResult, FSBox) {
        let box = try FSBox()
        let file = try box.file("in/a.jpg")
        let attrs = FixedGPSAttributes(gps: GPSCoordinate(latitude: 50.0647, longitude: 19.945))
        let processor = FileRuleProcessor(attributes: attrs, operations: FSBoxOperations(trashFolder: box.path("kosz")), history: try FileHistoryStore(path: ":memory:"), placeNamer: namer)
        var reserved = Set<String>()
        return (processor.process(path: file, in: WatchedFolder(path: box.path("in"), previewOnly: false, rules: rules), dryRun: false, reserved: &reserved), box)
    }

    @Test func aPlaceNameDrivesTheTargetFolderAndTheCondition() throws {
        let namer = FakeNamer(result: .found(PlaceName(city: "Kraków", area: "Małopolskie", country: "Polska")))
        let box = try FSBox(); defer { box.cleanup() }
        let move = FileRule(name: "Miasto", conditions: .leaf(Condition(.gpsPlace, .equals, .text("kraków"))),
                            actions: [.move(destination: FilePattern(box.path("out") + "/{gps.country}/{gps.city}"), conflict: .number)])
        let file = try box.file("in/a.jpg")
        let processor = FileRuleProcessor(attributes: FixedGPSAttributes(gps: GPSCoordinate(latitude: 50.06, longitude: 19.94)), operations: FSBoxOperations(trashFolder: box.path("kosz")),
                                          history: try FileHistoryStore(path: ":memory:"), placeNamer: namer)
        var reserved = Set<String>()
        _ = processor.process(path: file, in: WatchedFolder(path: box.path("in"), previewOnly: false, rules: [move]), dryRun: false, reserved: &reserved)
        #expect(box.exists("out/Polska/Kraków/a.jpg"))
    }

    @Test func disabledOrFailingLookupIsUnknownNeverAMatchNorAnOutsideMatch() throws {
        let negated = FileRule(name: "Nie Kraków", conditions: .leaf(Condition(.gpsPlace, .equals, .text("Kraków"), negated: true)), actions: [.trash])
        let (r1, b1) = try process([negated], namer: FakeNamer(result: .unavailable("wyłączone"))); defer { b1.cleanup() }
        #expect(r1.matched.isEmpty && b1.exists("in/a.jpg"))
        let (r2, b2) = try process([negated], namer: FakeNamer(result: .found(PlaceName(city: "Warszawa")))); defer { b2.cleanup() }
        #expect(r2.matched.count == 1)                                                           // znane inne miejsce: negacja działa
    }

    @Test func rulesOnlyAskForNamesWhenTheyNeedThem() {
        #expect(FileRule(name: "A", conditions: .leaf(Condition(.gpsPlace, .contains, .text("x"))), actions: [.trash]).needsPlaceName)
        #expect(FileRule(name: "B", actions: [.move(destination: FilePattern("~/{gps.city}"), conflict: .number)]).needsPlaceName)
        #expect(!FileRule(name: "C", actions: [.move(destination: FilePattern("~/{gps.lat}"), conflict: .number)]).needsPlaceName)
        #expect(SystemPlaceNamer(defaults: UserDefaults(suiteName: "geo-\(UUID().uuidString)")!).lookup(GPSCoordinate(latitude: 50, longitude: 19)) != .nothing)   // wyłączone domyślnie
    }
}

/// Czyta prawdziwe atrybuty pliku, ale ustawia współrzędne (plik testowy nie jest prawdziwym zdjęciem z GPS).
private struct FixedGPSAttributes: FileAttributeReading {
    let gps: GPSCoordinate
    func read(path: String) throws -> FileSnapshot {
        var s = try SystemFileAttributes().read(path: path)
        s.gps = gps
        return s
    }
}
