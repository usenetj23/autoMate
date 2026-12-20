import Foundation
import Testing
@testable import AutoMateFiles

/// Z1.13: reguły z Twoich eksportów Hazela (`HazelSamples`) na „folderze Downloads” z plikami o różnym wieku, tagach i rodzajach.
/// Atrybuty są sfałszowane (wiek, tagi), pliki fizycznie istnieją; podgląd niczego nie zmienia. Oczekiwane decyzje wynikają z opisu
/// zachowania Hazela, a nie z naszego kodu.
@Suite struct HazelParityTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private struct Case {
        let name: String
        var added: Date?
        var tags: [String] = []
        var directory = false
        var types: Set<String> = ["public.data"]
    }

    private func decisions(for cases: [Case], rules: [FileRule]) throws -> [String: [String]] {
        let box = try FSBox(); defer { box.cleanup() }
        let fake = FakeFileAttributes()
        for item in cases {
            let path = try box.file("Downloads/\(item.name)")
            fake.set(FileSnapshot(
                path: path, isDirectory: item.directory, contentTypes: item.types.union(item.directory ? ["public.folder"] : []),
                dateAdded: item.added, dateCreated: item.added, dateModified: item.added, tags: item.tags))
        }
        let history = try FileHistoryStore(path: ":memory:")
        let operations = FSBoxOperations(trashFolder: box.path("kosz"))
        let moment = now
        let processor = FileRuleProcessor(attributes: fake, operations: operations, history: history, now: { moment })
        let folder = WatchedFolder(path: box.path("Downloads"), rules: rules)
        var out: [String: [String]] = [:]
        for item in cases {
            var reserved = Set<String>()
            let result = processor.process(path: box.path("Downloads/\(item.name)"), in: folder, dryRun: true, reserved: &reserved)
            out[item.name] = result.matched.flatMap { rule in
                rule.outcomes.compactMap { $0.status == .previewed ? "\(rule.ruleName): \($0.planned.action.kindName)" : nil }
            }
        }
        return out
    }

    /// Kolejność jak w zestawie Downloads użytkownika: znaczniki i „nowe” przekazują dalej, sortowanie i Kosz kończą.
    private var downloadsRules: [FileRule] {
        [HazelSamples.installTag, HazelSamples.newlyAdded, HazelSamples.screenshots, HazelSamples.moveToTrash]
    }

    @Test func aFreshScreenshotIsMarkedNewAndSortedButNeverTrashed() throws {
        let d = try decisions(for: [Case(name: "Screenshot 2026-11-01.png", added: daysAgo(0.1), types: ["public.png", "public.image"])], rules: downloadsRules)
        #expect(d["Screenshot 2026-11-01.png"] == ["Newly Added Items: setColorLabel", "Move Screenshots: move"])
    }

    @Test func anOldInstallerIsTaggedMarkedNewOnceAndThenTrashed() throws {
        let d = try decisions(for: [Case(name: "setup.dmg", added: daysAgo(10), types: ["public.disk-image"])], rules: downloadsRules)
        #expect(d["setup.dmg"] == ["Install Tag: addTags", "Newly Added Items: setColorLabel", "Move To Trash: trash"])
    }

    @Test func noDELETETagProtectsAnOldFileFromTheTrashRule() throws {
        let d = try decisions(for: [Case(name: "umowa.pdf", added: daysAgo(30), tags: ["noDELETE"], types: ["com.adobe.pdf"])], rules: downloadsRules)
        #expect(d["umowa.pdf"] == ["Newly Added Items: setColorLabel"])
    }

    @Test func foldersAreNeverMarkedNorTrashed() throws {
        let d = try decisions(for: [Case(name: "Projekt", added: daysAgo(40), directory: true)], rules: downloadsRules)
        #expect(d["Projekt"] == [])
    }

    @Test func aFileWithAnUnknownDateIsNeverTrashedNorMarked() throws {
        // najważniejsza zasada bezpieczeństwa: „nie w ciągu 7 dni” dla nieznanej daty to „nieznane”, nie „tak”
        let d = try decisions(for: [Case(name: "tajemniczy.txt", added: nil, types: ["public.plain-text"])], rules: downloadsRules)
        #expect(d["tajemniczy.txt"] == [])
    }

    @Test func aRecentFileOutsideAnyRuleIsLeftAlone() throws {
        let d = try decisions(for: [Case(name: "notatki.txt", added: daysAgo(2), types: ["public.plain-text"])], rules: [HazelSamples.installTag, HazelSamples.moveToTrash])
        #expect(d["notatki.txt"] == [])
    }

    @Test func theSevenDayBoundaryIsInclusiveLikeHazel() throws {
        let boundary = try decisions(for: [Case(name: "dokladnie-7.txt", added: daysAgo(7)), Case(name: "osiem.txt", added: daysAgo(8))], rules: [HazelSamples.moveToTrash])
        #expect(boundary["dokladnie-7.txt"] == [])                        // dokładnie 7 dni temu jest jeszcze „w ciągu ostatnich 7 dni”
        #expect(boundary["osiem.txt"] == ["Move To Trash: trash"])
    }
}
