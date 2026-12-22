import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

// Wyzwalacz czasu i monitor: proste odczyty i zapisy dla widoków (szkic to enum z danymi).
extension TriggerEditorModel {
    private var timeSchedule: TimeSchedule? {
        get {
            guard case .time(let schedule) = draft.kind else { return nil }
            return schedule
        }
        set {
            if let newValue { draft.kind = .time(newValue) }
        }
    }

    public var timeUnit: TimeSchedule.Unit {
        get { timeSchedule?.unit ?? .daily }
        set {
            guard var schedule = timeSchedule, schedule.unit != newValue else { return }
            let old = schedule.unit.event
            schedule.unit = newValue
            // „Co tydzień” to jeden dzień; bez tego wszystkie zaznaczone dni robiły z niego „codziennie”.
            if newValue == .weekly, schedule.weekdays.count != 1 {
                let today = Self.isoWeekday(of: currentDate)
                schedule.weekdays = [schedule.weekdays.contains(today) ? today : schedule.weekdays.min() ?? today]
            }
            timeSchedule = schedule
            // Słowo zdarzenia to jednostka: zaznaczenie i osobna akcja przechodzą na nowe słowo.
            draft.events = [newValue.event]
            if let action = draft.eventActions.removeValue(forKey: old) { draft.eventActions[newValue.event] = action }
        }
    }

    /// Godzina i minuta jako data dzisiejsza (dla `DatePicker`); zapis bierze z niej tylko godzinę i minutę.
    public var timeOfDay: Date {
        get { Self.date(minutes: (timeSchedule?.hour ?? 0) * 60 + (timeSchedule?.minute ?? 0), now: currentDate) }
        set {
            guard var schedule = timeSchedule else { return }
            let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            schedule.hour = parts.hour ?? 0
            schedule.minute = parts.minute ?? 0
            timeSchedule = schedule
        }
    }

    /// Pora, o której odpala przypomnienie z samą datą.
    public var reminderDayTime: Date {
        get {
            guard case .reminder(let spec) = draft.kind else { return currentDate }
            return Self.date(minutes: spec.dayMinutes, now: currentDate)
        }
        set {
            guard case .reminder(let spec) = draft.kind else { return }
            draft.kind = .reminder(ReminderSpec(lists: spec.lists, dayMinutes: Self.minutes(of: newValue)))
        }
    }

    public func isWeekdaySelected(_ day: Int) -> Bool { timeSchedule?.weekdays.contains(day) ?? false }

    public func toggleWeekday(_ day: Int) {
        guard var schedule = timeSchedule else { return }
        if schedule.unit == .weekly {
            schedule.weekdays = [day]
        } else if schedule.weekdays.contains(day) {
            schedule.weekdays.remove(day)
        } else {
            schedule.weekdays.insert(day)
        }
        timeSchedule = schedule
    }

    /// Dzień tygodnia 1 = poniedziałek … 7 = niedziela (jak w `TimeSchedule.weekdays`).
    static func isoWeekday(of date: Date) -> Int {
        (Calendar.current.component(.weekday, from: date) + 5) % 7 + 1
    }

    public var hasBetween: Bool {
        get { timeSchedule?.between != nil }
        set {
            guard var schedule = timeSchedule else { return }
            schedule.between = newValue ? (schedule.between ?? .init(fromMinutes: 9 * 60, toMinutes: 17 * 60)) : nil
            timeSchedule = schedule
        }
    }

    public var betweenFrom: Date {
        get { Self.date(minutes: timeSchedule?.between?.fromMinutes ?? 9 * 60, now: currentDate) }
        set {
            guard var schedule = timeSchedule, var between = schedule.between else { return }
            between.fromMinutes = Self.minutes(of: newValue)
            schedule.between = between
            timeSchedule = schedule
        }
    }

    public var betweenTo: Date {
        get { Self.date(minutes: timeSchedule?.between?.toMinutes ?? 17 * 60, now: currentDate) }
        set {
            guard var schedule = timeSchedule, var between = schedule.between else { return }
            between.toMinutes = Self.minutes(of: newValue)
            schedule.between = between
            timeSchedule = schedule
        }
    }

    public var catchUp: Bool {
        get { timeSchedule?.catchUp ?? false }
        set {
            guard var schedule = timeSchedule else { return }
            schedule.catchUp = newValue
            timeSchedule = schedule
        }
    }

    /// „Najbliższe: jutro 8:00”; tę samą funkcję liczy demon, więc podgląd nie obiecuje nic innego.
    public var nextTimeFire: Date? { timeSchedule?.next(after: currentDate) }

    public var nextTimeFireText: String {
        nextTimeFire.map { L("Najbliższe odpalenie: \(whenText($0))") } ?? L("Harmonogram nigdy nie wypada.")
    }

    // MARK: - Monitory

    /// Podłączone monitory oraz zaznaczone, które teraz są odłączone (to nie błąd: monitor bywa tylko w pracy).
    public var monitorRows: [ChoiceRow] {
        guard case .monitor(let selected) = draft.kind else { return [] }
        let ids = Set(selected.map(\.id))
        let known = Set(monitors.map(\.id))
        let offline = selected.filter { !known.contains($0.id) }.map { ChoiceRow(ref: $0, isSelected: true) }
        return offline + monitors.map { ChoiceRow(ref: $0, isSelected: ids.contains($0.id)) }
    }

    public func isMonitorConnected(_ ref: NamedRef) -> Bool { monitors.contains { $0.id == ref.id } }

    public func toggleMonitor(_ ref: NamedRef) {
        guard case .monitor(let selected) = draft.kind else { return }
        draft.kind = .monitor(displays: Self.toggled(selected, ref) { $0.id == ref.id })
    }

    // MARK: -

    private static func date(minutes: Int, now: Date) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now) ?? now
    }

    private static func minutes(of date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
