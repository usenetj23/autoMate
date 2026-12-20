import Foundation
import Testing
@testable import AutoMateFiles

private let warsaw: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()
private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ s: Int = 0) -> Date {
    warsaw.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
}
private let polish = PatternRenderer(calendar: warsaw, locale: Locale(identifier: "pl_PL"))
private let english = PatternRenderer(calendar: warsaw, locale: Locale(identifier: "en_US"))
private let now = at(2026, 11, 6, 15, 30, 45)

private let file = FileSnapshot(
    path: "/Users/x/Downloads/Zrzut ekranu.png", dateAdded: at(2026, 10, 1, 8, 5, 9), dateCreated: at(2025, 3, 7, 23, 59, 58),
    dateModified: at(2026, 1, 15, 0, 0, 0))

@Suite struct PatternRendererTests {
    @Test func baseTokensComeFromTheFileName() throws {
        #expect(try polish.render(FilePattern("{name}-kopia.{extension}"), for: file, now: now) == "Zrzut ekranu-kopia.png")
        #expect(try polish.render(FilePattern("[{fileName}]"), for: file, now: now) == "[Zrzut ekranu.png]")
        #expect(try polish.render(FilePattern("{counter}"), for: file, now: now, counter: 7) == "7")
        #expect(try polish.render(FilePattern("bez tokenów"), for: file, now: now) == "bez tokenów")
    }

    @Test func dateTokensUseTheirSourceAndTwoDigitFields() throws {
        #expect(try polish.render(FilePattern("{year}-{month}-{day} {hour}:{minute}:{second}"), for: file, now: now) == "2025-03-07 23:59:58")   // utworzenia
        #expect(try polish.render(FilePattern("{added.year}/{added.month}/{added.day}"), for: file, now: now) == "2026/10/01")
        #expect(try polish.render(FilePattern("{modified.hour}{modified.minute}{modified.second}"), for: file, now: now) == "000000")
        #expect(try polish.render(FilePattern("{now.year}{now.month}{now.day}-{now.hour}{now.minute}"), for: file, now: now) == "20261106-1530")
    }

    @Test func monthAndWeekdayNamesFollowTheLocale() throws {
        #expect(try polish.render(FilePattern("{now.monthName} {now.weekday}"), for: file, now: now) == "listopad piątek")
        #expect(try english.render(FilePattern("{now.monthName} {now.weekday}"), for: file, now: now) == "November Friday")
        #expect(try polish.render(FilePattern("{added.monthName}"), for: file, now: now) == "październik")
    }

    @Test func datesAreReadInTheCalendarsTimeZoneNotUTC() throws {
        // 23:30 UTC 5 listopada to już 6 listopada, 00:30 w Warszawie.
        let late = FileSnapshot(path: "/x/a", dateCreated: Date(timeIntervalSince1970: at(2026, 11, 6, 0, 30).timeIntervalSince1970))
        #expect(try polish.render(FilePattern("{day}"), for: late, now: now) == "06")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(try PatternRenderer(calendar: utc, locale: Locale(identifier: "pl_PL")).render(FilePattern("{day}"), for: late, now: now) == "05")
    }

    @Test func aMissingDateIsAnErrorNotAZero() {
        let bare = FileSnapshot(path: "/x/a")
        #expect(throws: PatternRenderError.missingDate("utworzenia")) { try polish.render(FilePattern("{year}"), for: bare, now: now) }
        #expect(throws: PatternRenderError.missingDate("dodania")) { try polish.render(FilePattern("{added.year}"), for: bare, now: now) }
        #expect(throws: PatternRenderError.missingDate("modyfikacji")) { try polish.render(FilePattern("{modified.day}"), for: bare, now: now) }
        #expect((try? polish.render(FilePattern("{now.year}"), for: bare, now: now)) == "2026")                // zegar jest zawsze
    }

    @Test func unknownTokensAndBrokenPatternsAreErrors() {
        #expect(throws: PatternRenderError.self) { try polish.render(FilePattern("{yeer}"), for: file, now: now) }
        #expect(throws: PatternRenderError.self) { try polish.render(FilePattern("{name"), for: file, now: now) }
    }

    @Test func destinationsExpandTheHomeFolderAndAreStandardised() throws {
        let home = NSHomeDirectory()
        #expect(try polish.renderDestination(FilePattern("~/Archiwum/{added.year}"), for: file, now: now) == home + "/Archiwum/2026")
        #expect(try polish.renderDestination(FilePattern("/Volumes/Dysk//Kopie/./{year}/"), for: file, now: now) == "/Volumes/Dysk/Kopie/2025")
        #expect(throws: PatternRenderError.self) { try polish.renderDestination(FilePattern("wzgledna"), for: file, now: now) }
    }

    @Test func renderedNamesAreValidatedAgainstWhatMacOSRejects() {
        #expect(throws: PatternRenderError.self) { try polish.renderName(FilePattern("{name}/x"), for: file, now: now) }
        #expect(throws: PatternRenderError.self) { try polish.renderName(FilePattern("a:b"), for: file, now: now) }
        #expect(throws: PatternRenderError.self) { try polish.renderName(FilePattern("{name}."), for: file, now: now) }
        #expect(throws: PatternRenderError.self) { try polish.renderName(FilePattern("{extension}"), for: FileSnapshot(path: "/x/Makefile"), now: now) }   // pusta nazwa
        #expect(throws: PatternRenderError.self) { try polish.renderName(FilePattern(String(repeating: "ż", count: 128)), for: file, now: now) }            // 256 bajtów
        #expect((try? polish.renderName(FilePattern(String(repeating: "ż", count: 127)), for: file, now: now))?.utf8.count == 254)
        #expect((try? polish.renderName(FilePattern("{added.year} {name}.{extension}"), for: file, now: now)) == "2026 Zrzut ekranu.png")
    }

    @Test func numberingFollowsFinder() {
        #expect(PatternRenderer.numbered("plik.txt", 2) == "plik 2.txt")
        #expect(PatternRenderer.numbered("Folder", 3) == "Folder 3")
        #expect(PatternRenderer.numbered("a.tar.gz", 2) == "a.tar 2.gz")
        #expect(PatternRenderer.numbered(".ukryty", 2) == ".ukryty 2")
    }
}
