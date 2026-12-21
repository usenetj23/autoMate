import Foundation
@testable import AutoMateFiles

let week = RelativeDuration(amount: 1, unit: .week)

/// Reguły z eksportów Hazela użytkownika zapisane w modelu autoMate (sprawdzają, że model je wyraża).
enum HazelSamples {
    static let moveToTrash = FileRule(
        name: "Stare do Kosza",
        conditions: .group(.all, [
            .leaf(Condition(.dateAdded, .inLast, .duration(week), negated: true)),
            .leaf(Condition(.kind, .conformsTo, .text("public.folder"), negated: true)),
            .leaf(Condition(.tags, .contains, .text("noDELETE"), negated: true)),
        ]),
        actions: [.trash])

    static let newlyAdded = FileRule(
        name: "Nowe pliki",
        conditions: .group(.all, [
            .leaf(Condition(.dateAdded, .isAfterLastMatched)),
            .leaf(Condition(.kind, .conformsTo, .text("public.folder"), negated: true)),
        ]),
        actions: [.setColorLabel(ColorLabel(5))], continueMatching: true)

    static let installTag = FileRule(
        name: "Znacznik instalatora",
        conditions: .group(.any, [
            .leaf(Condition(.fileExtension, .equals, .text("dmg"))),
            .leaf(Condition(.fileExtension, .equals, .text("iso"))),
            .leaf(Condition(.fileExtension, .equals, .text("pkg"))),
        ]),
        actions: [.addTags(["installation"])], continueMatching: true)

    static let screenshots = FileRule(
        name: "Zrzuty ekranu",
        conditions: .group(.all, [.leaf(Condition(.name, .contains, .text("screenshot")))]),
        actions: [.move(destination: FilePattern("~/Screenshots/{year}/{month}"), conflict: .number)])

    static let textFiles = FileRule(
        name: "Pliki tekstowe",
        conditions: .group(.all, [.leaf(Condition(.fileExtension, .equals, .text("txt")))]),
        actions: [
            .rename(pattern: FilePattern("{added.year}-{added.month}-{added.day} {name}.{extension}"), conflict: .number),
            .move(destination: FilePattern("~/Notatki/Poczta"), conflict: .number),
        ])

    static let sort = FileRule(name: "Sort", conditions: .always, actions: [.move(destination: FilePattern("~/Documents/{year}"), conflict: .skip)])
}

