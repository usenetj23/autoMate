import Foundation
import Testing
@testable import AutoMateFiles

@Suite struct FilePatternTests {
    @Test func segmentsSplitLiteralsAndTokens() {
        #expect(FilePattern("~/Archiwum/{year}/{month}").segments == [.literal("~/Archiwum/"), .token("year"), .literal("/"), .token("month")])
        #expect(FilePattern("{name}-{counter}.{extension}").tokens == ["name", "counter", "extension"])
        #expect(FilePattern("bez tokenów").tokens.isEmpty)
        #expect(FilePattern("").segments == [])
    }

    @Test func malformedBracesAreRejected() {
        for raw in ["{name", "name}", "{}", "{{name}}", "a{b{c}d}"] {
            #expect(FilePattern(raw).segments == nil, "\(raw)")
            #expect(FilePattern("/tmp/\(raw)").destinationProblem != nil, "\(raw)")
        }
    }

    @Test func everyDocumentedDateTokenIsKnown() {
        for source in FilePattern.dateSources {
            for field in FilePattern.dateFields {
                #expect(FilePattern.knownTokens.contains(source + field), "\(source + field)")
            }
        }
        #expect(FilePattern("~/x/{added.year}/{now.monthName}/{modified.day}").destinationProblem == nil)
        #expect(FilePattern("~/x/{yeer}").destinationProblem?.contains("yeer") == true)
        #expect(FilePattern("~/x/{later.year}").destinationProblem != nil)
    }

    @Test func destinationsMustBeAbsoluteAndStayInsideTheirPath() {
        #expect(FilePattern("/Users/x/Pobrane").destinationProblem == nil)
        #expect(FilePattern("~/Downloads/{year}").destinationProblem == nil)
        #expect(FilePattern("~").destinationProblem == nil)
        #expect(FilePattern("Pobrane/x").destinationProblem != nil)             // względna
        #expect(FilePattern("~/a/../b").destinationProblem != nil)             // cofanie
        #expect(FilePattern("").destinationProblem != nil)
        #expect(FilePattern("~/a..b/c").destinationProblem == nil)             // „..” tylko jako cały człon
    }

    @Test func namePatternsCannotEscapeTheFolderOrEndWithADot() {
        #expect(FilePattern("{name}-kopia.{extension}").nameProblem == nil)
        #expect(FilePattern("wallpaper {year}-{month}-{day}.png").nameProblem == nil)
        #expect(FilePattern("a/b").nameProblem != nil)                        // przeniósłby plik do innego katalogu
        #expect(FilePattern("a:b").nameProblem != nil)
        #expect(FilePattern("plik.").nameProblem != nil)
        #expect(FilePattern("{name}.").nameProblem != nil)
        #expect(FilePattern("{path}").nameProblem != nil)                     // nieznany token
        #expect(FilePattern("").nameProblem != nil)
    }
}
