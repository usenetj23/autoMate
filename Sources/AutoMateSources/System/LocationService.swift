import CoreLocation
import Foundation

/// Lokalizacja i jej zgoda, wspólne dla Wi-Fi (SSID bez zgody jest ukryty) i słońca (współrzędne).
/// Menedżer powstaje na głównym wątku (tam wracają wywołania delegata). Ostatnia znana pozycja jest pamiętana
/// w `UserDefaults`, więc słońce działa od razu po starcie, a lokalizacja odświeża się w tle.
public final class LocationService: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    public static let shared = LocationService()

    public enum Authorization: Sendable { case granted, denied, undetermined }

    private static let latitudeKey = "autoMate.lastLatitude"
    private static let longitudeKey = "autoMate.lastLongitude"

    public let box: LocationBox
    private let lock = NSLock()
    private var manager: CLLocationManager?
    /// Klucz = kto czeka; ponowny start tego samego klienta zastępuje jego wpis zamiast dopisywać kolejny.
    private var oneShot: [String: @Sendable () -> Void] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]

    override private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.latitudeKey) != nil {
            box = LocationBox(Coordinate(
                latitude: defaults.double(forKey: Self.latitudeKey), longitude: defaults.double(forKey: Self.longitudeKey)))
        } else {
            box = LocationBox()
        }
        super.init()
    }

    /// Zgoda; odczyt bez monitu.
    public var authorization: Authorization {
        onMain { Self.map(self.makeManagerIfNeeded().authorizationStatus) }
    }

    /// Prosi o zgodę (monit tylko raz, gdy nieustalona) i, gdy jest przyznana, o jednorazową pozycję.
    public func ensureStarted() {
        onMain {
            let manager = self.makeManagerIfNeeded()
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorizedAlways, .authorized, .authorizedWhenInUse: manager.requestLocation()   // jak `granted` niżej
            default: break
            }
        }
    }

    /// Wywoła `handler` raz, przy najbliższej zmianie zgody (źródło ponawia wtedy start).
    public func onceOnAuthorizationChange(key: String, _ handler: @escaping @Sendable () -> Void) {
        lock.withLock { oneShot[key] = handler }
    }

    /// Wywoływane przy każdej zmianie położenia (słońce przelicza terminy).
    @discardableResult
    public func addLocationObserver(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = handler }
        return id
    }

    public func removeLocationObserver(_ id: UUID) {
        lock.withLock { observers[id] = nil }
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if Self.map(manager.authorizationStatus) == .granted { manager.requestLocation() }
        let handlers = lock.withLock { defer { oneShot = [:] }; return Array(oneShot.values) }
        handlers.forEach { $0() }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let coordinate = Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        box.coordinate = coordinate
        UserDefaults.standard.set(coordinate.latitude, forKey: Self.latitudeKey)
        UserDefaults.standard.set(coordinate.longitude, forKey: Self.longitudeKey)
        let handlers = lock.withLock { Array(observers.values) }
        handlers.forEach { $0() }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // Bez pozycji słońce zostaje przy ostatniej znanej; brak zgody zgłasza źródło statusem.
    }

    // MARK: -

    private static func map(_ status: CLAuthorizationStatus) -> Authorization {
        switch status {
        case .authorizedAlways, .authorized, .authorizedWhenInUse: .granted
        case .denied, .restricted: .denied
        default: .undetermined
        }
    }

    private func makeManagerIfNeeded() -> CLLocationManager {
        if let manager { return manager }
        let created = CLLocationManager()
        created.delegate = self
        created.desiredAccuracy = kCLLocationAccuracyKilometer
        manager = created
        return created
    }

    private func onMain<T>(_ work: @escaping () -> T) -> T {
        Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }
}
