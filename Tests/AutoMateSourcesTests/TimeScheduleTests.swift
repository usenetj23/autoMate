import Foundation
import Testing
@testable import AutoMateSources

private let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    return c
}()

/// 2026-11-06 to piątek.
private func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 11) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}

private func next(_ s: TimeSchedule, _ after: Date) -> Date? { s.next(after: after, calendar: calendar) }

@Suite struct TimeScheduleTests {
    @Test func dailyAtHourTodayThenTomorrow() {
        let s = TimeSchedule(unit: .daily, hour: 8, minute: 30)
        #expect(next(s, date(6, 7, 0)) == date(6, 8, 30))
        #expect(next(s, date(6, 8, 30)) == date(7, 8, 30))   // moment równy `after` już minął
    }

    @Test func dailyRespectsWeekdays() {
        let s = TimeSchedule(unit: .daily, hour: 8, minute: 0, weekdays: [1, 2, 3, 4, 5])
        #expect(next(s, date(6, 9, 0)) == date(9, 8, 0))     // po piątku następny jest poniedziałek
    }

    @Test func weeklyPicksNextSelectedDay() {
        let s = TimeSchedule(unit: .weekly, hour: 10, minute: 0, weekdays: [3])
        #expect(next(s, date(6, 9, 0)) == date(11, 10, 0))   // środa
    }

    @Test func everyMinutesAlignedToMidnight() {
        let s = TimeSchedule(unit: .minutes, every: 15)
        #expect(next(s, date(6, 10, 7)) == date(6, 10, 15))
        #expect(next(s, date(6, 23, 50)) == date(7, 0, 0))
    }

    @Test func everyHoursUsesMinuteOffset() {
        let s = TimeSchedule(unit: .hours, every: 2, minute: 5)
        #expect(next(s, date(6, 1, 0)) == date(6, 2, 5))
        #expect(next(s, date(6, 2, 5)) == date(6, 4, 5))
    }

    @Test func betweenLimitsMoments() {
        let s = TimeSchedule(unit: .hours, every: 1, between: .init(fromMinutes: 9 * 60, toMinutes: 11 * 60))
        #expect(next(s, date(6, 3, 0)) == date(6, 9, 0))
        #expect(next(s, date(6, 11, 0)) == date(7, 9, 0))
    }

    @Test func betweenOvernightWraps() {
        let s = TimeSchedule(unit: .hours, every: 1, between: .init(fromMinutes: 22 * 60, toMinutes: 1 * 60))
        #expect(next(s, date(6, 12, 0)) == date(6, 22, 0))
        #expect(next(s, date(6, 23, 0)) == date(7, 0, 0))
        #expect(next(s, date(7, 1, 0)) == date(7, 22, 0))
    }

    @Test func noWeekdaysMeansNever() {
        #expect(next(TimeSchedule(unit: .daily, weekdays: []), date(6, 0, 0)) == nil)
    }

    @Test func dstGapStillGivesAMoment() {
        // 2026-03-29 02:30 nie istnieje w Warszawie.
        let s = TimeSchedule(unit: .daily, hour: 2, minute: 30)
        let result = next(s, date(29, 1, 0, month: 3))
        #expect(result != nil)
        #expect(result! > date(29, 1, 0, month: 3))
        #expect(result! < date(30, 1, 0, month: 3))
    }

    @Test func problems() {
        #expect(TimeSchedule(unit: .daily).problem == nil)
        #expect(TimeSchedule(unit: .minutes, every: 0).problem != nil)
        #expect(TimeSchedule(unit: .minutes, every: 1441).problem != nil)
        #expect(TimeSchedule(unit: .hours, every: 25).problem != nil)
        #expect(TimeSchedule(unit: .daily, hour: 24).problem != nil)
        #expect(TimeSchedule(unit: .daily, minute: 60).problem != nil)
        #expect(TimeSchedule(unit: .daily, weekdays: []).problem != nil)
        #expect(TimeSchedule(unit: .daily, weekdays: [8]).problem != nil)
        #expect(TimeSchedule(unit: .hours, between: .init(fromMinutes: 1440, toMinutes: 0)).problem != nil)
    }
}
