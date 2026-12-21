import AutoMateCore
import Foundation

/// Reguła wskazująca kolejne momenty: wspólna dla harmonogramu czasu i wschodu/zachodu słońca.
public protocol MomentSchedule: Sendable {
    /// Termin przegapiony przez uśpienie odpala raz po wybudzeniu.
    var catchUp: Bool { get }
    /// Pierwszy moment ściśle po `after`; `nil`, gdy reguła nigdy nie wypada (albo jeszcze nie da się go policzyć).
    func next(after: Date, calendar: Calendar) -> Date?
}

/// Harmonogram wyzwalacza czasu. Czysta logika: „kiedy następny raz”, bez timerów i systemu.
public struct TimeSchedule: Hashable, Sendable, MomentSchedule {
    public enum Unit: String, CaseIterable, Sendable { case minutes, hours, daily, weekly }

    /// Przedział „między” w minutach od północy; `from > to` przechodzi przez północ.
    public struct Window: Hashable, Sendable {
        public var fromMinutes: Int
        public var toMinutes: Int
        public init(fromMinutes: Int, toMinutes: Int) {
            self.fromMinutes = fromMinutes
            self.toMinutes = toMinutes
        }

        func contains(_ minute: Int) -> Bool {
            fromMinutes <= toMinutes
                ? (fromMinutes...toMinutes).contains(minute)
                : minute >= fromMinutes || minute <= toMinutes
        }
    }

    public static let allWeekdays: Set<Int> = [1, 2, 3, 4, 5, 6, 7]

    public var unit: Unit
    /// Co ile minut lub godzin (`minutes`, `hours`).
    public var every: Int
    public var hour: Int
    public var minute: Int
    /// 1 = poniedziałek … 7 = niedziela.
    public var weekdays: Set<Int>
    public var between: Window?
    /// „Nie pomijaj”: termin przegapiony przez uśpienie odpala raz po wybudzeniu.
    public var catchUp: Bool

    public init(
        unit: Unit, every: Int = 1, hour: Int = 0, minute: Int = 0,
        weekdays: Set<Int> = TimeSchedule.allWeekdays, between: Window? = nil, catchUp: Bool = false
    ) {
        self.unit = unit
        self.every = every
        self.hour = hour
        self.minute = minute
        self.weekdays = weekdays
        self.between = between
        self.catchUp = catchUp
    }

    /// Komunikat po polsku albo `nil`, gdy harmonogram jest poprawny.
    public var problem: String? {
        if unit == .minutes, !(1...1440).contains(every) { return L("Powtarzanie co N minut: N musi mieścić się w zakresie 1…1440.") }
        if unit == .hours, !(1...24).contains(every) { return L("Powtarzanie co N godzin: N musi mieścić się w zakresie 1…24.") }
        if !(0...23).contains(hour) { return L("Godzina musi mieścić się w zakresie 0…23.") }
        if !(0...59).contains(minute) { return L("Minuta musi mieścić się w zakresie 0…59.") }
        if weekdays.isEmpty { return L("Wybierz co najmniej jeden dzień tygodnia.") }
        if !weekdays.isSubset(of: Self.allWeekdays) { return L("Niepoprawny dzień tygodnia.") }
        if let between, !(0..<1440).contains(between.fromMinutes) || !(0..<1440).contains(between.toMinutes) {
            return L("Przedział „między” musi mieścić się w ciągu doby.")
        }
        return nil
    }

    /// Pierwszy moment ściśle po `after`; `nil`, gdy harmonogram nigdy nie wypada.
    public func next(after: Date, calendar: Calendar = .current) -> Date? {
        // Przy zmianie czasu z letniego na zimowy ta sama godzina ścienna wypada dwa razy. Każdy z dwóch przebiegów (pierwsze
        // i drugie wystąpienie) jest rosnący, więc najbliższy termin to mniejszy z ich wyników; sam `.first` gubił całą
        // powtórzoną godzinę (harmonogram „co N minut” milkł na godzinę).
        let first = scan(after: after, calendar: calendar, policy: .first)
        let last = scan(after: after, calendar: calendar, policy: .last)
        return [first, last].compactMap { $0 }.min()
    }

    private func scan(after: Date, calendar: Calendar, policy: Calendar.RepeatedTimePolicy) -> Date? {
        let minutes = momentsOfDay
        guard !minutes.isEmpty, problem == nil else { return nil }
        let firstDay = calendar.startOfDay(for: after)
        // Tydzień + 1 dzień obejmuje każdy zestaw dni, także gdy dzisiejsze terminy już minęły.
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: firstDay),
                  weekdays.contains(Self.isoWeekday(of: day, calendar: calendar)) else { continue }
            // Dziś terminy sprzed `after` pomijamy bez pytania kalendarza („co minutę” to inaczej 1440 obliczeń dat przy każdym
            // terminie). Zapas 2 h pokrywa przesunięcie zegara przy zmianie czasu; dokładne porównanie robi pętla.
            let skip = offset == 0 ? Self.firstCandidate(in: minutes, after: after, dayStart: day) : 0
            for minute in minutes[skip...] {
                guard let moment = calendar.date(
                    bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day,
                    matchingPolicy: .nextTime, repeatedTimePolicy: policy, direction: .forward)
                else { continue }
                if moment > after { return moment }
            }
        }
        return nil
    }

    static let clockShiftMargin = 120

    /// Indeks pierwszej minuty doby, która może wypaść po `after` (wyszukiwanie binarne na rosnącej liście).
    static func firstCandidate(in minutes: [Int], after: Date, dayStart: Date) -> Int {
        let elapsed = Int(after.timeIntervalSince(dayStart) / 60) - clockShiftMargin
        var low = 0, high = minutes.count
        while low < high {
            let middle = (low + high) / 2
            if minutes[middle] < elapsed { low = middle + 1 } else { high = middle }
        }
        return min(low, minutes.count)
    }

    /// Minuty doby, w których harmonogram wypada (rosnąco).
    private var momentsOfDay: [Int] {
        let all: [Int]
        switch unit {
        case .minutes: all = every > 0 ? Array(stride(from: 0, to: 1440, by: every)) : []
        case .hours: all = every > 0 ? Array(stride(from: minute, to: 1440, by: every * 60)) : []
        case .daily, .weekly: all = [hour * 60 + minute]
        }
        guard let between else { return all }
        return all.filter(between.contains)
    }

    private static func isoWeekday(of date: Date, calendar: Calendar) -> Int {
        let gregorian = calendar.component(.weekday, from: date)   // 1 = niedziela
        return gregorian == 1 ? 7 : gregorian - 1
    }
}
