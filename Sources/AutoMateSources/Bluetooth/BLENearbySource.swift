import CoreBluetooth
import Foundation
import AutoMateCore

/// Urządzenie BLE, na które czeka wyzwalacz: fragment nazwy z reklamy, najsłabszy akceptowany sygnał (RSSI, dBm;
/// im bliżej zera, tym bliżej urządzenie) i czas ciszy, po którym urządzenie uznajemy za oddalone.
public struct BLENearbyMatch: Hashable, Sendable {
    public static let rssiLimits: ClosedRange<Int> = -100 ... -30
    public static let absentLimits: ClosedRange<Int> = 10...3_600

    public var namePart: String
    public var minRSSI: Int
    public var absentSeconds: Int

    public init(namePart: String, minRSSI: Int = -75, absentSeconds: Int = 60) {
        self.namePart = namePart
        self.minRSSI = minRSSI
        self.absentSeconds = absentSeconds
    }

    public var problem: String? {
        if namePart.trimmingCharacters(in: .whitespaces).isEmpty { return L("Podaj fragment nazwy urządzenia Bluetooth.") }
        if !Self.rssiLimits.contains(minRSSI) { return L("Siła sygnału musi mieścić się w zakresie −100…−30 dBm.") }
        if !Self.absentLimits.contains(absentSeconds) { return L("Czas ciszy musi mieścić się między 10 sekundami a godziną.") }
        return nil
    }

    func accepts(name: String?, rssi: Int) -> Bool {
        let part = namePart.trimmingCharacters(in: .whitespaces)
        guard let name, rssi >= minRSSI, !part.isEmpty else { return false }
        return name.localizedCaseInsensitiveContains(part)
    }
}

public protocol BLEScanning: Sendable {
    /// Zaczyna skanować reklamy BLE (z powtórzeniami, bo bez nich RSSI się nie odświeża).
    /// Rzuca `SourceError`; `retry` woła skaner, gdy zgoda została przyznana po nieudanym starcie.
    func start(
        onAdvertisement: @escaping @Sendable (_ name: String?, _ rssi: Int) -> Void,
        retry: @escaping @Sendable () -> Void) throws
    /// Idempotentne; zatrzymuje skanowanie.
    func stop()
}

/// `ble.<nazwa>.nearby`: czy urządzenie o pasującej nazwie jest w zasięgu z wystarczającym sygnałem.
/// Skanowanie BLE obciąża baterię, więc źródło startuje tylko wtedy, gdy istnieje taki wyzwalacz (leniwy start).
/// Bez odpytywania: jeden timer na najbliższy termin (wygaśnięcie po ciszy dłuższej niż `absentSeconds` albo koniec
/// okna ustalania stanu).
///
/// **Klucz nie istnieje, dopóki stan nie jest ustalony** (jak w `PlaceSource`): detektor odpala tylko, gdy klucz jest po obu
/// stronach, więc urządzenie, które już leży obok przy starcie źródła (restart agenta, wymiana demona po zmianie
/// innego wyzwalacza), nie odpala „w zasięgu” po raz drugi. Pierwsza pasująca reklama ustawia `true`, a brak reklamy
/// przez `settleSeconds` od startu ustawia `false`; dopiero potem zmiany są zdarzeniami.
public final class BLENearbySource: EventSource, @unchecked Sendable {
    public let id = "ble"
    public let provides: Set<StateKey> = ["ble.*"]
    public let requires: Set<Permission> = [.bluetooth]
    public let debounce: Duration = .zero

    /// Tyle czekamy po starcie na pierwszą reklamę, zanim uznamy urządzenie za nieobecne.
    public static let settleSeconds: TimeInterval = 8

    private let matches: [String: BLENearbyMatch]
    private let scanner: any BLEScanning
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var lastSeen: [String: Date] = [:]
    /// `nil` = jeszcze nieustalony (klucz nie istnieje).
    private var nearby: [String: Bool] = [:]
    private var settleDeadline = Date.distantPast
    private var timer: Task<Void, Never>?
    private var retry: (@Sendable () -> Void)?

    public static func key(_ name: String) -> StateKey { StateKey("ble.\(name).nearby") }

    public init(
        matches: [String: BLENearbyMatch], scanner: any BLEScanning,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.matches = matches
        self.scanner = scanner
        self.clock = clock
        self.now = now
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { retry = handler } }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        if matches.isEmpty { return }
        let retry = lock.withLock { self.retry } ?? {}
        lock.withLock {
            self.emit = emit
            lastSeen = [:]
            nearby = [:]
            settleDeadline = now().addingTimeInterval(Self.settleSeconds)
            arm()
        }
        do {
            try scanner.start(onAdvertisement: { [weak self] name, rssi in self?.observe(name: name, rssi: rssi) }, retry: retry)
        } catch {
            lock.withLock {
                timer?.cancel()
                timer = nil
                self.emit = nil
            }
            throw error
        }
    }

    public func stop() async {
        scanner.stop()
        lock.withLock {
            timer?.cancel()
            timer = nil
            emit = nil
        }
    }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: nearby.map { (Self.key($0.key), .bool($0.value)) }) }
    }

    private func observe(name: String?, rssi: Int) {
        guard let name, !name.isEmpty else { return }                // reklamy bez nazwy nigdy nie pasują: bez blokady i bez pracy
        lock.withLock {
            guard let emit else { return }
            let moment = now()
            var update: [StateKey: StateValue] = [:]
            var changed = false
            for (key, match) in matches where match.accepts(name: name, rssi: rssi) {
                lastSeen[key] = moment
                if nearby[key] != true {
                    nearby[key] = true
                    update[Self.key(key)] = .bool(true)
                    changed = true
                }
            }
            // Zwykła reklama tylko wydłuża termin, a timer (jeśli wystrzeli za wcześnie) sam się przeuzbroi w `expire`:
            // przy dziesiątkach reklam na sekundę nie tworzymy za każdym razu nowego zadania.
            if changed || timer == nil { arm() }
            if !update.isEmpty { emit(StateUpdate(set: update)) }
        }
    }

    private func expire() {
        lock.withLock {
            guard let emit else { return }
            let moment = now()
            var update: [StateKey: StateValue] = [:]
            for (key, match) in matches {
                switch nearby[key] {
                case nil:
                    // Okno ustalania minęło bez reklamy: urządzenia nie ma.
                    if moment >= settleDeadline {
                        nearby[key] = false
                        update[Self.key(key)] = .bool(false)
                    }
                case true?:
                    if let seen = lastSeen[key], moment.timeIntervalSince(seen) < TimeInterval(match.absentSeconds) { continue }
                    nearby[key] = false
                    update[Self.key(key)] = .bool(false)
                case false?:
                    break
                }
            }
            timer = nil
            arm()
            if !update.isEmpty { emit(StateUpdate(set: update)) }
        }
    }

    /// Wołane pod `lock`. Jeden timer na najbliższy termin: koniec okna ustalania (dla nieustalonych) albo wygaśnięcie
    /// (dla będących w pobliżu); gdy nic nie czeka, brak timera.
    private func arm() {
        timer?.cancel()
        timer = nil
        let current = now()
        let deadlines = matches.compactMap { key, match -> Date? in
            switch nearby[key] {
            case nil: settleDeadline
            case true?: lastSeen[key].map { $0.addingTimeInterval(TimeInterval(match.absentSeconds)) }
            case false?: nil
            }
        }
        guard let nearest = deadlines.min() else { return }
        let clock = self.clock
        timer = makeTimer(on: clock, delay: .seconds(max(0, nearest.timeIntervalSince(current))))
    }

    /// Termin liczony synchronicznie, by testy z `ManualClock` były deterministyczne (jak w `TimeSource`).
    private func makeTimer<C: Clock>(on clock: C, delay: Duration) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: delay)
        return Task { [weak self] in
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            self?.expire()
        }
    }
}

/// Skaner CoreBluetooth. Menedżer działa na własnej kolejce szeregowej (reklamy BLE przychodzą setkami na sekundę i nie mogą
/// obciążać głównego wątku) i żyje tak długo jak skaner (także po nieudanym starcie),
/// bo odpowiedź na monit o zgodę przychodzi do jego delegata i wtedy ponawiamy start.
public final class SystemBLEScanner: NSObject, BLEScanning, CBCentralManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var manager: CBCentralManager?
    private var onAdvertisement: (@Sendable (String?, Int) -> Void)?
    private var retry: (@Sendable () -> Void)?
    private var wantsScan = false
    /// Cały dostęp do menedżera i jego delegat idą tą kolejką, więc kolejność start/stop jest zachowana.
    private let queue = DispatchQueue(label: "pl.automate.ble", qos: .utility)

    public override init() { super.init() }

    public func start(
        onAdvertisement: @escaping @Sendable (String?, Int) -> Void, retry: @escaping @Sendable () -> Void
    ) throws {
        switch CBCentralManager.authorization {
        case .denied, .restricted: throw SourceError.denied(.bluetooth)
        default: break
        }
        lock.withLock {
            self.onAdvertisement = onAdvertisement
            self.retry = retry
            wantsScan = true
        }
        queue.async { [self] in
            if let existing = lock.withLock({ manager }) {
                if existing.state == .poweredOn { beginScan(existing) }
            } else {
                // Samo utworzenie menedżera wywołuje monit o zgodę (jeśli nieustalona).
                let created = CBCentralManager(delegate: self, queue: queue)
                lock.withLock { manager = created }
            }
        }
        if CBCentralManager.authorization == .notDetermined { throw SourceError.unavailable(L("oczekiwanie na zgodę na Bluetooth")) }
    }

    public func stop() {
        lock.withLock {
            wantsScan = false
            onAdvertisement = nil
        }
        queue.async { [self] in lock.withLock { manager }?.stopScan() }
    }

    private func beginScan(_ manager: CBCentralManager) {
        guard lock.withLock({ wantsScan }) else { return }
        manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            beginScan(central)
            // Zgoda mogła właśnie zostać przyznana po nieudanym starcie: rejestr ponawia wtedy start.
            lock.withLock { retry }?()
        case .unauthorized:
            lock.withLock { retry }?()
        default: break
        }
    }

    public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let rssi = RSSI.intValue
        guard rssi != 127 else { return }                     // 127 = „RSSI niedostępne”
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        lock.withLock { onAdvertisement }?(name, rssi)
    }
}

/// Urządzenie BLE zobaczone podczas jednorazowego skanowania („Wykryj urządzenia” w formularzu).
public struct BLEFound: Equatable, Sendable, Identifiable {
    public let name: String
    /// Najsilniejszy sygnał (dBm) z całego skanowania.
    public let rssi: Int
    public var id: String { name }
    public init(name: String, rssi: Int) {
        self.name = name
        self.rssi = rssi
    }
}

public enum BLEDiscovery {
    /// Skanuje `duration` i zwraca urządzenia, które podały nazwę (bez nazwy nie da się ich wskazać fragmentem),
    /// od najsilniejszego sygnału. Rzuca `SourceError` ze skanera (brak zgody, Bluetooth wyłączony).
    public static func scan<C: Clock>(
        with scanner: any BLEScanning, duration: Duration, clock: C
    ) async throws -> [BLEFound] where C.Duration == Duration {
        let strongest = ScanBox()
        try scanner.start(onAdvertisement: { name, rssi in
            guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            strongest.record(name, rssi)
        }, retry: {})
        defer { scanner.stop() }
        try await clock.sleep(until: clock.now.advanced(by: duration), tolerance: nil)
        return strongest.found
    }

    public static func scan(with scanner: any BLEScanning, duration: Duration = .seconds(6)) async throws -> [BLEFound] {
        try await scan(with: scanner, duration: duration, clock: ContinuousClock())
    }

    private final class ScanBox: @unchecked Sendable {
        private let lock = NSLock()
        private var best: [String: Int] = [:]

        func record(_ name: String, _ rssi: Int) {
            lock.withLock { best[name] = max(best[name] ?? Int.min, rssi) }
        }

        var found: [BLEFound] {
            lock.withLock { best.map { BLEFound(name: $0.key, rssi: $0.value) } }
                .sorted { ($0.rssi, $1.name) > ($1.rssi, $0.name) }
        }
    }
}
