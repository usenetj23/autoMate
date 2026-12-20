import Foundation
import Testing
@testable import AutoMateFiles

private let warsaw: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()

private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    warsaw.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private let evaluator = ConditionEvaluator(calendar: warsaw)

private func transition(_ condition: Condition, _ snapshot: FileSnapshot, now: Date, lastMatched: Date? = nil) -> Date? {
    evaluator.nextTransition(of: .leaf(condition), for: snapshot, context: EvaluationContext(now: now, dateLastMatched: lastMatched))
}

private func result(_ condition: Condition, _ snapshot: FileSnapshot, at moment: Date, lastMatched: Date? = nil) -> Bool {
    evaluator.matches(condition, for: snapshot, context: EvaluationContext(now: moment, dateLastMatched: lastMatched))
}

@Suite struct InLastTransitionTests {
    private func inLast(_ amount: Int, _ unit: RelativeUnit, negated: Bool = false) -> Condition {
        Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: amount, unit: unit)), negated: negated)
    }

    /// Warunek jest prawdziwy jeszcze w chwili `data + okres` (granica włączna), więc pierwsza sekunda z innym wynikiem to `+ 1 s`.
    @Test func aWeekOldRuleFlipsInTheSecondAfterAddedPlusSevenDays() {
        let added = at(2026, 11, 3, 8, 30)
        let t = transition(inLast(1, .week), FileSnapshot(path: "/x", dateAdded: added), now: at(2026, 11, 6))
        #expect(t == at(2026, 11, 10, 8, 30).addingTimeInterval(1))
        #expect(result(inLast(1, .week), FileSnapshot(path: "/x", dateAdded: added), at: at(2026, 11, 10, 8, 30)))
    }

    @Test func theResultFlipsInTheVeryFirstSecondOfTheTransitionForManyDurationsAndDates() {
        let durations: [(Int, RelativeUnit)] = [(1, .minute), (90, .minute), (1, .hour), (3, .hour), (1, .day), (7, .day), (2, .week),
                                                 (1, .month), (3, .month), (12, .month), (1, .year), (2, .year)]
        // Zwykły dzień, koniec miesiąca, rok przestępny, początek i koniec roku oraz obie zmiany czasu w Polsce.
        let nows = [at(2026, 11, 6), at(2026, 3, 31), at(2028, 3, 1), at(2026, 12, 31, 23, 0), at(2026, 3, 29, 1, 30),
                    at(2026, 10, 25, 1, 30), at(2024, 2, 29, 12, 0), at(2026, 1, 31, 12, 0)]
        let ageOffsets: [TimeInterval] = [0, 1, 60, 3600, 86_400 * 1.5, 86_400 * 20]
        var checked = 0
        for now in nows {
            for (amount, unit) in durations {
                guard let lower = warsaw.date(byAdding: unit.calendarComponent, value: -amount, to: now) else { continue }
                for offset in ageOffsets {
                    let added = lower.addingTimeInterval(offset)
                    guard added <= now else { continue }
                    let snapshot = FileSnapshot(path: "/x", dateAdded: added)
                    let condition = inLast(amount, unit)
                    guard result(condition, snapshot, at: now) else { continue }                    // tylko te, które teraz są prawdziwe
                    let t = try! #require(transition(condition, snapshot, now: now), "\(amount) \(unit) dla \(added) względem \(now)")
                    #expect(t > now)
                    #expect(result(condition, snapshot, at: t.addingTimeInterval(-1)), "tuż przed \(t): \(amount) \(unit), plik \(added)")
                    #expect(!result(condition, snapshot, at: t), "w chwili \(t): \(amount) \(unit), plik \(added)")
                    checked += 1
                }
            }
        }
        #expect(checked > 300)                                                                     // przypadków faktycznie sprawdzono dużo
    }

    @Test func monthEndsDoNotBreakTheTransition() {
        // 31 stycznia + 1 miesiąc nie istnieje: moment zmiany ma i tak spełniać definicję z ewaluatora.
        let condition = inLast(1, .month)
        let added = at(2026, 1, 31, 12, 0)
        let t = try! #require(transition(condition, FileSnapshot(path: "/x", dateAdded: added), now: at(2026, 2, 10)))
        #expect(result(condition, FileSnapshot(path: "/x", dateAdded: added), at: t.addingTimeInterval(-1)))
        #expect(!result(condition, FileSnapshot(path: "/x", dateAdded: added), at: t))
        #expect(t >= at(2026, 2, 28, 0, 0) && t <= at(2026, 3, 4, 0, 0))
    }

    @Test func negationDoesNotMoveTheTransition() {
        let snapshot = FileSnapshot(path: "/x", dateAdded: at(2026, 11, 3))
        let positive = transition(inLast(7, .day), snapshot, now: at(2026, 11, 6))
        #expect(positive != nil)
        #expect(transition(inLast(7, .day, negated: true), snapshot, now: at(2026, 11, 6)) == positive)
    }

    @Test func anAlreadyFlippedOrUnknownConditionNeverTransitionsAgain() {
        #expect(transition(inLast(7, .day), FileSnapshot(path: "/x", dateAdded: at(2026, 10, 1)), now: at(2026, 11, 6)) == nil)   // stary: fałsz na zawsze
        #expect(transition(inLast(7, .day), FileSnapshot(path: "/x", dateAdded: nil), now: at(2026, 11, 6)) == nil)               // nieznana data
        #expect(transition(inLast(0, .day), FileSnapshot(path: "/x", dateAdded: at(2026, 11, 5)), now: at(2026, 11, 6)) == nil)     // zły okres
    }

    @Test func aFutureDateStaysTrueUntilItsOwnWindowEnds() {
        let future = at(2026, 11, 20)
        let t = transition(inLast(7, .day), FileSnapshot(path: "/x", dateAdded: future), now: at(2026, 11, 6))
        #expect(t == at(2026, 11, 27).addingTimeInterval(1))
    }

    @Test func everyDateAttributeAndTheLastMatchedStateAreCovered() {
        let date = at(2026, 11, 5)
        let snapshot = FileSnapshot(path: "/x", dateAdded: date, dateCreated: date, dateModified: date, dateLastOpened: date)
        let now = at(2026, 11, 6)
        for attribute in [FileAttribute.dateAdded, .dateCreated, .dateModified, .dateLastOpened] {
            let t = transition(Condition(attribute, .inLast, .duration(RelativeDuration(amount: 2, unit: .day))), snapshot, now: now)
            #expect(t == at(2026, 11, 7).addingTimeInterval(1), "\(attribute)")
        }
        let matched = transition(Condition(.dateLastMatched, .inLast, .duration(RelativeDuration(amount: 3, unit: .day))),
                                 FileSnapshot(path: "/x"), now: now, lastMatched: date)
        #expect(matched == at(2026, 11, 8).addingTimeInterval(1))
        #expect(transition(Condition(.dateLastMatched, .inLast, .duration(RelativeDuration(amount: 3, unit: .day))), FileSnapshot(path: "/x"), now: now) == nil)
    }
}

@Suite struct OtherTransitionTests {
    @Test func isTodayFlipsAtMidnightAndFutureDaysFlipTwice() {
        let now = at(2026, 11, 6, 15, 0)
        let today = Condition(.dateCreated, .isToday)
        #expect(transition(today, FileSnapshot(path: "/x", dateCreated: at(2026, 11, 6, 9, 0)), now: now) == at(2026, 11, 7, 0, 0))
        #expect(transition(today, FileSnapshot(path: "/x", dateCreated: at(2026, 11, 5, 9, 0)), now: now) == nil)            // wczoraj: koniec
        #expect(transition(today, FileSnapshot(path: "/x", dateCreated: at(2026, 11, 8, 9, 0)), now: now) == at(2026, 11, 8, 0, 0))
        #expect(transition(today, FileSnapshot(path: "/x", dateCreated: nil), now: now) == nil)
        // Zmiana czasu: doba 25-godzinna kończy się o północy lokalnej, nie 24 h po poprzedniej.
        let fallBack = at(2026, 10, 25, 12, 0)
        #expect(transition(today, FileSnapshot(path: "/x", dateCreated: at(2026, 10, 25, 8, 0)), now: fallBack) == at(2026, 10, 26, 0, 0))
    }

    @Test func conditionsThatDoNotDependOnTheClockNeverTransition() {
        let snapshot = FileSnapshot(path: "/x/a.pdf", size: 5, dateAdded: at(2026, 11, 5), tags: ["a"], colorLabel: 2)
        let now = at(2026, 11, 6)
        let constants: [Condition] = [
            Condition(.fileExtension, .equals, .text("pdf")), Condition(.size, .greaterThan, .number(1)),
            Condition(.tags, .contains, .text("a")), Condition(.colorLabel, .equals, .number(2)), Condition(.isLocked, .isTrue),
            Condition(.dateAdded, .isBefore, .date(at(2027, 1, 1))), Condition(.dateAdded, .isAfter, .date(at(2020, 1, 1))),
            Condition(.dateAdded, .isAfterLastMatched), Condition(.kind, .conformsTo, .text("public.pdf")),
        ]
        for condition in constants { #expect(transition(condition, snapshot, now: now) == nil, "\(condition)") }
    }

    @Test func aTreeTransitionsAtTheEarliestLeaf() {
        let snapshot = FileSnapshot(path: "/x", dateAdded: at(2026, 11, 5), dateCreated: at(2026, 11, 6, 9, 0))
        let tree: ConditionNode = .group(.all, [
            .leaf(Condition(.fileName, .contains, .text("x"))),
            .group(.any, [
                .leaf(Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 10, unit: .day)))),   // 15.11
                .leaf(Condition(.dateCreated, .isToday)),                                                      // jutro o północy
            ]),
        ])
        let context = EvaluationContext(now: at(2026, 11, 6, 15, 0))
        #expect(evaluator.nextTransition(of: tree, for: snapshot, context: context) == at(2026, 11, 7, 0, 0))
        #expect(evaluator.nextTransition(of: .always, for: snapshot, context: context) == nil)
        #expect(evaluator.nextTransition(of: .group(.all, [.leaf(Condition(.fileName, .contains, .text("x")))]), for: snapshot, context: context) == nil)
    }
}
