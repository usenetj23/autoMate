import CoreLocation
import Foundation
import os
import AutoMateCore

/// Okrąg na mapie: środek (stopnie) i promień (metry). Wyzwalacz miejsca odpala się przy wejściu i wyjściu z niego.
public struct PlaceRegion: Hashable, Sendable {
    public static let radiusLimits: ClosedRange<Int> = 100...100_000
    public var latitude: Double
    public var longitude: Double
    public var radius: Int

    public init(latitude: Double, longitude: Double, radius: Int) {
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
    }

    /// Opis błędu albo `nil`; wspólny dla walidacji formularza i parsera pliku.
    public var problem: String? {
        if latitude == 0, longitude == 0 { return L("Ustaw środek miejsca (użyj bieżącej lokalizacji albo wpisz współrzędne).") }
        if !(latitude.isFinite && (-90...90).contains(latitude)) { return L("Szerokość geograficzna musi mieścić się w zakresie −90…90.") }
        if !(longitude.isFinite && (-180...180).contains(longitude)) { return L("Długość geograficzna musi mieścić się w zakresie −180…180.") }
        if !Self.radiusLimits.contains(radius) { return L("Promień musi mieścić się w zakresie 100…100000 m.") }
        return nil
    }
}

public protocol PlaceMonitoring: Sendable {
    /// Zaczyna obserwować okręgi (klucz = nazwa wyzwalacza). `onState` dostaje stan początkowy i każdą zmianę.
    /// Rzuca `SourceError`, gdy nasłuchu nie da się założyć.
    func start(_ regions: [String: PlaceRegion], onState: @escaping @Sendable (_ name: String, _ inside: Bool) -> Void) throws
    /// Idempotentne.
    func stop()
}

/// `place.<nazwa>.inside`: czy Mac jest w okręgu. Zdarzeniowo (monitorowanie regionów CoreLocation), bez odpytywania.
/// Klucz pojawia się dopiero po pierwszym ustaleniu stanu, więc start źródła niczego nie odpala (detektor wymaga
/// klucza po obu stronach). Lista miejsc jest stała (zmiana = nowe źródło).
public final class PlaceSource: EventSource, @unchecked Sendable {
    public let id = "place"
    public let provides: Set<StateKey> = ["place.*"]
    public let requires: Set<Permission> = [.location]
    public let debounce: Duration = .zero

    private let regions: [String: PlaceRegion]
    private let provider: any PlaceMonitoring
    private let gate: (@Sendable (_ retry: @escaping @Sendable () -> Void) throws -> Void)?
    private let lock = NSLock()
    private var retry: (@Sendable () -> Void)?
    private var inside: [String: Bool] = [:]

    public static func key(_ name: String) -> StateKey { StateKey("place.\(name).inside") }

    public init(
        regions: [String: PlaceRegion], provider: any PlaceMonitoring,
        gate: (@Sendable (_ retry: @escaping @Sendable () -> Void) throws -> Void)? = nil
    ) {
        self.regions = regions
        self.provider = provider
        self.gate = gate
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { retry = handler } }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        if regions.isEmpty { return }
        let retry = lock.withLock { self.retry } ?? {}
        try gate?(retry)
        lock.withLock { inside = [:] }
        try provider.start(regions) { [weak self] name, isInside in
            guard let self else { return }
            let changed = self.lock.withLock { () -> Bool in
                defer { self.inside[name] = isInside }
                return self.inside[name] != isInside
            }
            if changed { emit(StateUpdate(set: [Self.key(name): .bool(isInside)])) }
        }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: inside.map { (Self.key($0.key), .bool($0.value)) }) }
    }
}

/// Monitorowanie regionów przez własnego `CLLocationManager` (delegat wraca na głównym wątku).
/// Regiony CoreLocation są wspólne dla całej aplikacji i przeżywają restart procesu, więc przy starcie zdejmujemy te, których
/// nie ma na bieżącej liście (np. po usuniętym wyzwalaczu i zakończeniu procesu bez `stop`), a zgłoszenia o obcych
/// identyfikatorach są ignorowane.
public final class SystemPlaceMonitor: NSObject, PlaceMonitoring, CLLocationManagerDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "pl.automate", category: "place")
    /// Stan `unknown` bywa odpowiedzią na zbyt wczesne `requestState`: ponawiamy po chwili, kilka razy.
    private static let unknownRetryDelay: TimeInterval = 5
    private static let unknownRetries = 6

    private let lock = NSLock()
    private var manager: CLLocationManager?
    private var callback: (@Sendable (String, Bool) -> Void)?
    private var wanted: Set<String> = []
    private var retries: [String: Int] = [:]

    public override init() { super.init() }

    public func start(_ regions: [String: PlaceRegion], onState: @escaping @Sendable (String, Bool) -> Void) throws {
        stop()
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            throw SourceError.unavailable(L("monitorowanie miejsc jest niedostępne na tym Macu"))
        }
        lock.withLock {
            callback = onState
            wanted = Set(regions.keys)
            retries = [:]
        }
        onMain {
            let created = CLLocationManager()
            created.delegate = self
            self.lock.withLock { self.manager = created }
            for stale in created.monitoredRegions where !regions.keys.contains(stale.identifier) {
                created.stopMonitoring(for: stale)
            }
            let limit = created.maximumRegionMonitoringDistance
            for (name, place) in regions {
                // `maximumRegionMonitoringDistance` bywa ujemne albo zerowe (usługi lokalizacji wyłączone): wtedy bez ograniczenia.
                let radius = limit > 0 ? min(Double(place.radius), limit) : Double(place.radius)
                let region = CLCircularRegion(
                    center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                    radius: radius, identifier: name)
                region.notifyOnEntry = true
                region.notifyOnExit = true
                created.startMonitoring(for: region)
            }
        }
    }

    public func stop() {
        let old = lock.withLock { () -> CLLocationManager? in
            defer { manager = nil; callback = nil; wanted = []; retries = [:] }
            return manager
        }
        guard let old else { return }
        onMain {
            old.delegate = nil
            for region in old.monitoredRegions { old.stopMonitoring(for: region) }
        }
    }

    /// Stan początkowy pytamy dopiero po tym, jak system przyjął region (zbyt wczesne pytanie często kończy się `unknown`).
    public func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
        manager.requestState(for: region)
    }

    public func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: any Error) {
        Self.logger.error("monitorowanie miejsca nie powiodło się: \(error.localizedDescription, privacy: .public)")
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Self.logger.error("błąd lokalizacji: \(error.localizedDescription, privacy: .public)")
    }

    public func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        guard state != .unknown else {
            retryState(manager, region)
            return
        }
        report(region, inside: state == .inside)
    }

    public func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) { report(region, inside: true) }
    public func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) { report(region, inside: false) }

    private func retryState(_ manager: CLLocationManager, _ region: CLRegion) {
        let attempt = lock.withLock { () -> Int in
            retries[region.identifier, default: 0] += 1
            return retries[region.identifier] ?? 0
        }
        guard attempt <= Self.unknownRetries else { return }
        // Obiekty CoreLocation nie są `Sendable`, a wracamy na ten sam główny wątek, na którym je dostaliśmy.
        nonisolated(unsafe) let weakManager = manager
        nonisolated(unsafe) let pending = region
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.unknownRetryDelay) { [weak self] in
            guard let self, self.lock.withLock({ self.manager === weakManager }) else { return }
            weakManager.requestState(for: pending)
        }
    }

    private func report(_ region: CLRegion, inside: Bool) {
        let handler = lock.withLock { () -> (@Sendable (String, Bool) -> Void)? in
            wanted.contains(region.identifier) ? callback : nil          // obcy region z poprzedniego uruchomienia: ignorujemy
        }
        handler?(region.identifier, inside)
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }
}
