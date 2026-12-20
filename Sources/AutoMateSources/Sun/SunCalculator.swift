import Foundation

public struct Coordinate: Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum SunEvent: String, CaseIterable, Sendable {
    case sunrise, sunset
}

/// Wschód i zachód słońca (algorytm z „Almanac for Computers”, zenit 90,833° = oficjalny wschód). Czysta funkcja,
/// dokładność rzędu minut, co wystarcza do uruchamiania skrótów.
public enum SunCalculator {
    private static let zenith = 90.833

    /// Moment zdarzenia w lokalnej dobie `date` (wg `calendar`); `nil` przy dniu polarnym albo nocy polarnej.
    public static func time(_ event: SunEvent, onDayOf date: Date, coordinate: Coordinate, calendar: Calendar) -> Date? {
        let day = calendar.component(.day, from: date)
        let month = calendar.component(.month, from: date)
        let year = calendar.component(.year, from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let midnight = utc.date(from: DateComponents(year: year, month: month, day: day)),
              let dayOfYear = utc.ordinality(of: .day, in: .year, for: midnight) else { return nil }

        let lngHour = coordinate.longitude / 15
        let approx = Double(dayOfYear) + ((event == .sunrise ? 6 : 18) - lngHour) / 24
        let meanAnomaly = 0.9856 * approx - 3.289
        var trueLongitude = meanAnomaly + 1.916 * sin(rad(meanAnomaly)) + 0.020 * sin(rad(2 * meanAnomaly)) + 282.634
        trueLongitude = normalize(trueLongitude, 360)
        var rightAscension = deg(atan(0.91764 * tan(rad(trueLongitude))))
        rightAscension = normalize(rightAscension, 360)
        rightAscension += floor(trueLongitude / 90) * 90 - floor(rightAscension / 90) * 90
        rightAscension /= 15

        let sinDeclination = 0.39782 * sin(rad(trueLongitude))
        let cosDeclination = cos(asin(sinDeclination))
        let cosHour = (cos(rad(zenith)) - sinDeclination * sin(rad(coordinate.latitude)))
            / (cosDeclination * cos(rad(coordinate.latitude)))
        guard cosHour >= -1, cosHour <= 1 else { return nil }

        let hour = (event == .sunrise ? 360 - deg(acos(cosHour)) : deg(acos(cosHour))) / 15
        let localMean = hour + rightAscension - 0.06571 * approx - 6.622
        let universal = normalize(localMean - lngHour, 24)

        // Doba UTC może wypaść dzień przed lub po dobie lokalnej: wybieramy kandydata z właściwą datą lokalną.
        for shift in [0, -1, 1] {
            guard let base = utc.date(byAdding: .day, value: shift, to: midnight) else { continue }
            let candidate = base.addingTimeInterval(universal * 3600)
            if calendar.isDate(candidate, inSameDayAs: date) { return candidate }
        }
        return nil
    }

    private static func rad(_ degrees: Double) -> Double { degrees * .pi / 180 }
    private static func deg(_ radians: Double) -> Double { radians * 180 / .pi }
    private static func normalize(_ value: Double, _ modulus: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: modulus)
        return r < 0 ? r + modulus : r
    }
}

/// Współdzielone miejsce na ostatnią znaną lokalizację: dostawca zapisuje, `SunMoments` czyta.
public final class LocationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Coordinate?

    public init(_ coordinate: Coordinate? = nil) { value = coordinate }

    public var coordinate: Coordinate? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Wschód lub zachód słońca z przesunięciem (minuty, może być ujemne) jako reguła momentów.
public struct SunMoments: MomentSchedule {
    public let event: SunEvent
    public let offsetMinutes: Int
    private let location: LocationBox

    public var catchUp: Bool { false }

    public init(event: SunEvent, offsetMinutes: Int, location: LocationBox) {
        self.event = event
        self.offsetMinutes = offsetMinutes
        self.location = location
    }

    public func next(after: Date, calendar: Calendar) -> Date? {
        guard let coordinate = location.coordinate else { return nil }
        let shift = TimeInterval(offsetMinutes * 60)
        // Przesunięcie do ±12 h może przenieść termin do sąsiedniej doby, więc patrzymy kilka dób wokół.
        for offset in -2...3 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: after),
                  let moment = SunCalculator.time(event, onDayOf: day, coordinate: coordinate, calendar: calendar)
            else { continue }
            let target = moment.addingTimeInterval(shift)
            if target > after { return target }
        }
        return nil
    }
}
