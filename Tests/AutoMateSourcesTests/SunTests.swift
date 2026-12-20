import Foundation
import Testing
@testable import AutoMateSources

private func zoned(_ id: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: id)!
    return c
}

private func local(_ c: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
    c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private func minutes(_ date: Date, _ c: Calendar) -> Int {
    c.component(.hour, from: date) * 60 + c.component(.minute, from: date)
}

private let warsaw = Coordinate(latitude: 52.2297, longitude: 21.0122)

@Suite struct SunCalculatorTests {
    private let c = zoned("Europe/Warsaw")

    @Test func warsawSummerSolstice() throws {
        let rise = try #require(SunCalculator.time(.sunrise, onDayOf: local(c, 2026, 6, 21), coordinate: warsaw, calendar: c))
        let set = try #require(SunCalculator.time(.sunset, onDayOf: local(c, 2026, 6, 21), coordinate: warsaw, calendar: c))
        #expect(abs(minutes(rise, c) - (4 * 60 + 14)) <= 4)
        #expect(abs(minutes(set, c) - (21 * 60)) <= 4)
    }

    @Test func warsawWinterSolstice() throws {
        let rise = try #require(SunCalculator.time(.sunrise, onDayOf: local(c, 2026, 12, 21), coordinate: warsaw, calendar: c))
        let set = try #require(SunCalculator.time(.sunset, onDayOf: local(c, 2026, 12, 21), coordinate: warsaw, calendar: c))
        #expect(abs(minutes(rise, c) - (7 * 60 + 43)) <= 4)
        #expect(abs(minutes(set, c) - (15 * 60 + 25)) <= 4)
    }

    @Test func resultLandsOnTheRequestedLocalDay() throws {
        // Daleki zachód: UTC wypada już następnego dnia, a data lokalna ma się zgadzać.
        let la = zoned("America/Los_Angeles")
        let coordinate = Coordinate(latitude: 34.05, longitude: -118.24)
        let set = try #require(SunCalculator.time(.sunset, onDayOf: local(la, 2026, 6, 21), coordinate: coordinate, calendar: la))
        #expect(la.isDate(set, inSameDayAs: local(la, 2026, 6, 21)))
        #expect(abs(minutes(set, la) - (20 * 60 + 8)) <= 5)
    }

    @Test func polarDayAndNightGiveNil() {
        let tromso = Coordinate(latitude: 69.65, longitude: 18.96)
        let c = zoned("Europe/Oslo")
        #expect(SunCalculator.time(.sunrise, onDayOf: local(c, 2026, 6, 21), coordinate: tromso, calendar: c) == nil)
        #expect(SunCalculator.time(.sunset, onDayOf: local(c, 2026, 6, 21), coordinate: tromso, calendar: c) == nil)
        #expect(SunCalculator.time(.sunrise, onDayOf: local(c, 2026, 12, 21), coordinate: tromso, calendar: c) == nil)
    }

    @Test func sunriseIsBeforeSunsetAllYear() throws {
        for month in 1...12 {
            let day = local(c, 2026, month, 15)
            let rise = try #require(SunCalculator.time(.sunrise, onDayOf: day, coordinate: warsaw, calendar: c))
            let set = try #require(SunCalculator.time(.sunset, onDayOf: day, coordinate: warsaw, calendar: c))
            #expect(rise < set)
        }
    }
}

@Suite struct SunMomentsTests {
    private let c = zoned("Europe/Warsaw")

    @Test func nextAfterNowPicksTodayThenTomorrow() throws {
        let box = LocationBox(warsaw)
        let m = SunMoments(event: .sunset, offsetMinutes: 0, location: box)
        let morning = local(c, 2026, 6, 21, 8)
        let today = try #require(m.next(after: morning, calendar: c))
        #expect(c.isDate(today, inSameDayAs: morning))
        let night = local(c, 2026, 6, 21, 23)
        let tomorrow = try #require(m.next(after: night, calendar: c))
        #expect(c.isDate(tomorrow, inSameDayAs: local(c, 2026, 6, 22)))
    }

    @Test func offsetShiftsTheMoment() throws {
        let box = LocationBox(warsaw)
        let base = try #require(SunMoments(event: .sunrise, offsetMinutes: 0, location: box).next(after: local(c, 2026, 6, 21, 0), calendar: c))
        let later = try #require(SunMoments(event: .sunrise, offsetMinutes: 30, location: box).next(after: local(c, 2026, 6, 21, 0), calendar: c))
        let earlier = try #require(SunMoments(event: .sunrise, offsetMinutes: -30, location: box).next(after: local(c, 2026, 6, 21, 0), calendar: c))
        #expect(later.timeIntervalSince(base) == 1800)
        #expect(base.timeIntervalSince(earlier) == 1800)
    }

    @Test func negativeOffsetCanMoveBeforeNowToTheNextDay() throws {
        let box = LocationBox(warsaw)
        let m = SunMoments(event: .sunrise, offsetMinutes: -60, location: box)
        let after = local(c, 2026, 6, 21, 3, 30)     // godzinę przed wschodem (4:14) już minęło
        let next = try #require(m.next(after: after, calendar: c))
        #expect(c.isDate(next, inSameDayAs: local(c, 2026, 6, 22)))
    }

    @Test func noLocationNoMoment() {
        let m = SunMoments(event: .sunrise, offsetMinutes: 0, location: LocationBox())
        #expect(m.next(after: Date(), calendar: c) == nil)
    }

    @Test func locationArrivingLaterIsPickedUp() {
        let box = LocationBox()
        let m = SunMoments(event: .sunrise, offsetMinutes: 0, location: box)
        #expect(m.next(after: local(c, 2026, 6, 21, 0), calendar: c) == nil)
        box.coordinate = warsaw
        #expect(m.next(after: local(c, 2026, 6, 21, 0), calendar: c) != nil)
    }
}
