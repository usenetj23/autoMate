import Foundation
import Testing
@testable import AutoMateFiles

@Suite struct RuleSchemaTests {
    @Test func everyAttributeHasUniqueOperatorsAndEveryOperatorIsUsed() {
        var used = Set<ConditionOperator>()
        for attribute in FileAttribute.allCases {
            let specs = RuleSchema.operators(for: attribute)
            #expect(!specs.isEmpty, "\(attribute)")
            #expect(Set(specs.map(\.op)).count == specs.count, "\(attribute): powtórzony operator")
            used.formUnion(specs.map(\.op))
        }
        #expect(used == Set(ConditionOperator.allCases))                 // żadnego martwego operatora w modelu
    }

    @Test func attributeFamiliesGetTheirOperators() {
        #expect(RuleSchema.valueKind(of: .fileExtension, .equals) == .text)
        #expect(RuleSchema.valueKind(of: .fileExtension, .matchesRegex) == .text)
        #expect(RuleSchema.valueKind(of: .size, .greaterThan) == .size)
        #expect(RuleSchema.valueKind(of: .dateAdded, .inLast) == .duration)
        #expect(RuleSchema.valueKind(of: .dateAdded, .isAfterLastMatched) == FileAttributeNone.none)
        #expect(RuleSchema.valueKind(of: .dateLastMatched, .isEmpty) == FileAttributeNone.none)
        #expect(RuleSchema.valueKind(of: .dateLastMatched, .isAfterLastMatched) == nil)   // sens tylko dla dat pliku
        #expect(RuleSchema.valueKind(of: .tags, .contains) == .text)
        #expect(RuleSchema.valueKind(of: .colorLabel, .equals) == .colorLabel)
        #expect(RuleSchema.valueKind(of: .isLocked, .isTrue) == FileAttributeNone.none)
        #expect(RuleSchema.valueKind(of: .kind, .conformsTo) == .text)
        #expect(RuleSchema.valueKind(of: .name, .greaterThan) == nil)
    }

    @Test func validConditionsHaveNoProblem() {
        let valid: [Condition] = [
            Condition(.fileExtension, .equals, .text("fit")),
            Condition(.name, .contains, .text("screenshot")),
            Condition(.fileName, .matchesRegex, .text("^IMG_\\d+")),
            Condition(.kind, .conformsTo, .text("public.image")),
            Condition(.size, .greaterThan, .number(10_000_000)),
            Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 1, unit: .week)), negated: true),
            Condition(.dateAdded, .isAfterLastMatched),
            Condition(.dateCreated, .isToday),
            Condition(.dateModified, .isBefore, .date(Date(timeIntervalSince1970: 0))),
            Condition(.dateLastMatched, .isEmpty),
            Condition(.tags, .contains, .text("noDELETE"), negated: true),
            Condition(.colorLabel, .equals, .number(5)),
            Condition(.comment, .isEmpty),
            Condition(.isLocked, .isTrue),
        ]
        for condition in valid { #expect(RuleSchema.problem(for: condition) == nil, "\(condition)") }
    }

    @Test func invalidConditionsAreReported() {
        let invalid: [Condition] = [
            Condition(.fileExtension, .greaterThan, .number(1)),                         // zły operator
            Condition(.fileExtension, .equals, .text("")),                               // pusta wartość
            Condition(.name, .matchesRegex, .text("(")),                                 // regex nie kompiluje się
            Condition(.name, .equals, .number(3)),                                       // zły rodzaj wartości
            Condition(.size, .greaterThan, .number(-1)),
            Condition(.colorLabel, .equals, .number(8)),
            Condition(.colorLabel, .equals, .number(-1)),
            Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 0, unit: .day))),
            Condition(.dateAdded, .inLast, .duration(RelativeDuration(amount: 100_001, unit: .day))),
            Condition(.dateAdded, .isToday, .text("x")),                                 // operator bez wartości z wartością
            Condition(.isLocked, .isTrue, .number(1)),
        ]
        for condition in invalid { #expect(RuleSchema.problem(for: condition) != nil, "\(condition)") }
    }

    @Test func nestingDepthIsLimitedAndLeavesAreCollected() {
        let leaf = ConditionNode.leaf(Condition(.fileExtension, .equals, .text("pdf")))
        #expect(leaf.depth == 1)
        #expect(ConditionNode.always.depth == 1 && ConditionNode.always.leaves.isEmpty)
        var nested = leaf
        for _ in 0..<ConditionNode.maxDepth { nested = .group(.any, [nested, leaf]) }
        #expect(nested.depth == ConditionNode.maxDepth + 1)
        #expect(!RuleSchema.problems(in: nested).isEmpty)
        #expect(nested.leaves.count == ConditionNode.maxDepth + 1)
        #expect(RuleSchema.problems(in: .group(.all, [leaf, .group(.none, [leaf])])).isEmpty)
    }
}

/// `ValueKind.none` koliduje w zapisie z `Optional.none`, więc porównania w testach idą przez ten alias.
private enum FileAttributeNone { static let none: ValueKind? = ValueKind.none }
