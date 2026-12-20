import Foundation
import Testing

@testable import AutoMateHazelImport

/// Archiwum w XML (ręcznie): `$top.root` → obiekt klasy „Thing” z polami różnych rodzajów.
private let sampleArchive = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>$archiver</key><string>NSKeyedArchiver</string>
<key>$version</key><integer>100000</integer>
<key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
<key>$objects</key><array>
  <string>$null</string>
  <dict>
    <key>$class</key><dict><key>CF$UID</key><integer>9</integer></dict>
    <key>name</key><dict><key>CF$UID</key><integer>2</integer></dict>
    <key>items</key><dict><key>CF$UID</key><integer>3</integer></dict>
    <key>when</key><dict><key>CF$UID</key><integer>6</integer></dict>
    <key>flag</key><true/>
    <key>count</key><integer>3</integer>
    <key>ratio</key><real>0.5</real>
    <key>missing</key><dict><key>CF$UID</key><integer>0</integer></dict>
    <key>table</key><dict><key>CF$UID</key><integer>7</integer></dict>
    <key>shared</key><dict><key>CF$UID</key><integer>2</integer></dict>
  </dict>
  <string>Zażółć gęślą</string>
  <dict><key>$class</key><dict><key>CF$UID</key><integer>10</integer></dict>
    <key>NS.objects</key><array><dict><key>CF$UID</key><integer>2</integer></dict><dict><key>CF$UID</key><integer>4</integer></dict></array></dict>
  <dict><key>$class</key><dict><key>CF$UID</key><integer>11</integer></dict><key>NS.string</key><string>zagnieżdżony</string></dict>
  <integer>0</integer>
  <dict><key>$class</key><dict><key>CF$UID</key><integer>12</integer></dict><key>NS.time</key><real>1000.5</real></dict>
  <dict><key>$class</key><dict><key>CF$UID</key><integer>13</integer></dict>
    <key>NS.keys</key><array><dict><key>CF$UID</key><integer>2</integer></dict></array>
    <key>NS.objects</key><array><dict><key>CF$UID</key><integer>8</integer></dict></array></dict>
  <integer>42</integer>
  <dict><key>$classname</key><string>Thing</string><key>$classes</key><array><string>Thing</string><string>NSObject</string></array></dict>
  <dict><key>$classname</key><string>NSMutableArray</string><key>$classes</key><array><string>NSMutableArray</string><string>NSArray</string><string>NSObject</string></array></dict>
  <dict><key>$classname</key><string>NSMutableString</string><key>$classes</key><array><string>NSMutableString</string><string>NSString</string><string>NSObject</string></array></dict>
  <dict><key>$classname</key><string>NSDate</string><key>$classes</key><array><string>NSDate</string><string>NSObject</string></array></dict>
  <dict><key>$classname</key><string>NSMutableDictionary</string><key>$classes</key><array><string>NSMutableDictionary</string><string>NSDictionary</string><string>NSObject</string></array></dict>
</array></dict></plist>
"""

@Suite struct KeyedArchiveTests {
    private func decoded(_ xml: String = sampleArchive) throws -> ArchiveValue { try KeyedArchive.decode(Data(xml.utf8)) }

    @Test func decodesAnObjectWithItsClassNameAndScalarFields() throws {
        let root = try decoded()
        #expect(root.className == "Thing")
        #expect(root["name"]?.stringValue == "Zażółć gęślą")
        #expect(root["flag"]?.boolValue == true)
        #expect(root["count"]?.intValue == 3)
        #expect(root["ratio"]?.doubleValue == 0.5)
    }

    @Test func nullReferencesAndMissingKeysAreDistinct() throws {
        let root = try decoded()
        #expect(root["missing"] == ArchiveValue.null)
        #expect(root["nie ma takiego klucza"] == nil)
    }

    @Test func foundationCollectionsAndValuesBecomeSwiftValues() throws {
        let root = try decoded()
        #expect(root["items"]?.arrayValue?.compactMap(\.stringValue) == ["Zażółć gęślą", "zagnieżdżony"])
        #expect(root["when"]?.dateValue == Date(timeIntervalSinceReferenceDate: 1000.5))
        #expect(root["table"]?["Zażółć gęślą"]?.intValue == 42)
        #expect(root["table"]?.className == nil)                                        // zwykły słownik nie ma klasy obiektu
    }

    @Test func sharedReferencesDecodeToEqualValuesAndAreNotTreatedAsCycles() throws {
        let root = try decoded()
        #expect(root["shared"] == root["name"])
    }

    @Test func aCycleIsAnErrorNotAHang() {
        let cyclic = sampleArchive.replacingOccurrences(
            of: "<key>shared</key><dict><key>CF$UID</key><integer>2</integer></dict>",
            with: "<key>shared</key><dict><key>CF$UID</key><integer>1</integer></dict>")
        #expect(throws: KeyedArchiveError.cycle) { try KeyedArchive.decode(Data(cyclic.utf8)) }
    }

    @Test func aVeryDeepChainIsRejectedInsteadOfOverflowingTheStack() {
        // łańcuch obiektów, z których każdy wskazuje następny: bez limitu głębokości przepełniłby stos
        var objects = ["<string>$null</string>"]
        let count = 5_000
        for index in 1...count {
            let next = index < count ? "<dict><key>$class</key><dict><key>CF$UID</key><integer>\(count + 1)</integer></dict><key>next</key><dict><key>CF$UID</key><integer>\(index + 1)</integer></dict></dict>" : "<string>koniec</string>"
            objects.append(next)
        }
        objects.append("<dict><key>$classname</key><string>Thing</string></dict>")
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>$archiver</key><string>NSKeyedArchiver</string><key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict><key>$objects</key><array>\(objects.joined())</array></dict></plist>"
        #expect(throws: KeyedArchiveError.tooLarge) { try KeyedArchive.decode(Data(xml.utf8)) }
    }

    @Test func malformedInputsAreRejectedWithSpecificErrors() {
        #expect(throws: KeyedArchiveError.notAnArchive) { try KeyedArchive.decode(Data("to nie plist".utf8)) }
        #expect(throws: KeyedArchiveError.notAnArchive) { try KeyedArchive.decode(Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>a</key><integer>1</integer></dict></plist>".utf8)) }
        let badIndex = sampleArchive.replacingOccurrences(of: "<key>root</key><dict><key>CF$UID</key><integer>1</integer></dict>", with: "<key>root</key><dict><key>CF$UID</key><integer>99</integer></dict>")
        #expect(throws: KeyedArchiveError.badReference(99)) { try KeyedArchive.decode(Data(badIndex.utf8)) }
    }

    @Test func theBinaryFormatDecodesToTheSameTreeAsTheXMLOne() throws {
        let object = try PropertyListSerialization.propertyList(from: Data(sampleArchive.utf8), options: [], format: nil)
        let binary = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        #expect(try KeyedArchive.decode(binary) == decoded())
    }
}

/// Prywatne eksporty Hazela są poza gitem: bez nich te zestawy są pomijane.
let hasHazelFixtures = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures").path)

/// Prawdziwe eksporty użytkownika (kopie w `Fixtures/`): 13 plików, 34 reguły, wszystkie mają się dać zdekodować.
@Suite(.enabled(if: hasHazelFixtures)) struct RealExportDecodingTests {
    static var fixtures: [URL] {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".hazelrules") }.sorted().map { directory.appendingPathComponent($0) }
    }

    @Test func everyExportDecodesToARuleSet() throws {
        let files = Self.fixtures
        #expect(files.count == 13)
        var rules = 0
        for file in files {
            let root = try KeyedArchive.decode(try Data(contentsOf: file))
            #expect(root.className == "HazelRuleSet", "\(file.lastPathComponent)")
            let list = try #require(root["rules"]?.arrayValue, "\(file.lastPathComponent)")
            #expect(list.allSatisfy { $0.className == "HazelRule" })
            rules += list.count
        }
        #expect(rules == 34)
    }

    @Test func aRuleExposesItsNameCriteriaAndActions() throws {
        let file = try #require(Self.fixtures.first { $0.lastPathComponent == "DMGs.hazelrules" })
        let root = try KeyedArchive.decode(try Data(contentsOf: file))
        let rule = try #require(root["rules"]?.arrayValue?.first)
        #expect(rule["description"]?.stringValue == "DMG Files")
        #expect(rule["criteria"]?.arrayValue?.isEmpty == false)
        #expect(rule["actions"]?.arrayValue?.first?.className == "HazelOpenAction")
    }
}
