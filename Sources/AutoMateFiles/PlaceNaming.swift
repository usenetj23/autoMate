import AutoMateCore
import CoreLocation
import Foundation

/// Nazwa miejsca ze współrzędnych (miasto, region, kraj).
public struct PlaceName: Equatable, Sendable, Codable {
    public var city: String
    public var area: String
    public var country: String
    public init(city: String = "", area: String = "", country: String = "") { self.city = city; self.area = area; self.country = country }
    public var isEmpty: Bool { city.isEmpty && area.isEmpty && country.isEmpty }
}

public enum PlaceLookup: Equatable, Sendable {
    case found(PlaceName)
    /// Usługa odpowiedziała, że w tym miejscu nic nie ma (np. otwarte morze).
    case nothing
    /// Wyłączone w ustawieniach, brak sieci albo limit usługi: warunek jest „nieznany”.
    case unavailable(String)
}

public protocol PlaceNaming: Sendable {
    func lookup(_ coordinate: GPSCoordinate) -> PlaceLookup
}

/// Odwrotne geokodowanie przez `CLGeocoder` (usługa Apple). **Wysyła współrzędne zdjęć do Apple**, więc działa tylko po jawnym włączeniu
/// w Ustawieniach (`geocodingEnabled`, domyślnie wyłączone). Współrzędne są zaokrąglane do ~1 km (2 miejsca po przecinku) i buforowane,
/// więc seria zdjęć z jednego miejsca to jedno zapytanie, a zapytania idą po kolei z odstępem (usługa ma limity).
public final class SystemPlaceNamer: PlaceNaming, @unchecked Sendable {
    public static let enabledKey = "geocodingEnabled"
    public static let shared = SystemPlaceNamer()

    private let lock = NSLock()
    private var cache: [String: PlaceName?] = [:]
    private var lastRequest = Date.distantPast
    private let minimumInterval: TimeInterval = 1.2
    private let timeout: TimeInterval = 15
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static func key(_ c: GPSCoordinate) -> String { String(format: "%.2f,%.2f", c.latitude, c.longitude) }

    public func lookup(_ coordinate: GPSCoordinate) -> PlaceLookup {
        guard defaults.bool(forKey: Self.enabledKey) else { return .unavailable(L("Nazwy miejsc są wyłączone (Ustawienia → Prywatność).")) }
        let key = Self.key(coordinate)
        if let cached = lock.withLock({ cache[key] }) { return cached.map(PlaceLookup.found) ?? .nothing }
        // jedno zapytanie naraz i z odstępem; `lock` trzymany przez zapytanie szereguje wywołania
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[key] { return cached.map(PlaceLookup.found) ?? .nothing }
        let wait = minimumInterval - Date().timeIntervalSince(lastRequest)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        lastRequest = Date()
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let location = CLLocation(latitude: round(coordinate.latitude * 100) / 100, longitude: round(coordinate.longitude * 100) / 100)
        CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "pl_PL")) { marks, error in
            box.set(marks?.first, error: error)
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return .unavailable(L("Usługa nazw miejsc nie odpowiedziała.")) }
        let (mark, error) = box.get()
        if let error {
            if (error as? CLError)?.code == .geocodeFoundNoResult { cache[key] = .some(nil); return .nothing }
            return .unavailable(L("Usługa nazw miejsc: \(error.localizedDescription)"))
        }
        let name = mark.map { PlaceName(city: $0.locality ?? $0.subAdministrativeArea ?? "", area: $0.administrativeArea ?? "", country: $0.country ?? "") }
        if let name, !name.isEmpty { cache[key] = .some(name); return .found(name) }
        cache[key] = .some(nil)
        return .nothing
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var mark: CLPlacemark?
        private var error: Error?
        func set(_ mark: CLPlacemark?, error: Error?) { lock.withLock { self.mark = mark; self.error = error } }
        func get() -> (CLPlacemark?, Error?) { lock.withLock { (mark, error) } }
    }
}
