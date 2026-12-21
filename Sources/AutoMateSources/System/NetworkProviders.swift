import CoreWLAN
import Foundation
import Network
import AutoMateCore

/// `wifi.ssid`: SSID bieżącej sieci albo pusty tekst (brak połączenia). macOS ukrywa SSID bez zgody na lokalizację,
/// więc bez niej start zgłasza odmowę, zamiast po cichu nie widzieć niczego.
public final class SystemWiFiProvider: NSObject, SystemStateProviding, CWEventDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable () -> Void)?
    private var retry: (@Sendable () -> Void)?

    public override init() { super.init() }

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.wifiSSID: .string(CWWiFiClient.shared().interface()?.ssid() ?? "")]
    }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { retry = handler } }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        switch LocationService.shared.authorization {
        case .granted: break
        case .denied: throw SourceError.denied(.location)
        case .undetermined:
            LocationService.shared.ensureStarted()
            LocationService.shared.onceOnAuthorizationChange(key: "wifi") { [weak self] in self?.lock.withLock({ self?.retry })?() }
            throw SourceError.unavailable(L("oczekiwanie na zgodę na lokalizację"))
        }
        lock.withLock { self.onChange = onChange }
        let client = CWWiFiClient.shared()
        client.delegate = self
        do { try client.startMonitoringEvent(with: .ssidDidChange) } catch {
            throw SourceError.unavailable(L("nie można nasłuchiwać zmian Wi-Fi"))
        }
    }

    public func stop() {
        let client = CWWiFiClient.shared()
        try? client.stopMonitoringAllEvents()
        if client.delegate === self { client.delegate = nil }
        lock.withLock { onChange = nil }
    }

    public func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        lock.withLock { onChange }?()
    }

    /// Znane sieci (profile systemowe) i bieżąca, do listy wyboru.
    public static func knownNetworks() -> [String] {
        let interface = CWWiFiClient.shared().interface()
        var names: [String] = []
        if let profiles = interface?.configuration()?.networkProfiles.array as? [CWNetworkProfile] {
            names = profiles.compactMap(\.ssid)
        }
        if let current = interface?.ssid(), !names.contains(current) { names.append(current) }
        return names
    }
}

/// `lan.connected`: czy działa połączenie przewodowe. Zdarzeniowo przez `NWPathMonitor`, bez odpytywania.
public final class SystemLANProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var connected = false
    private var onChange: (@Sendable () -> Void)?

    public init() {}

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.lanConnected: .bool(lock.withLock { connected })]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let monitor = NWPathMonitor(requiredInterfaceType: .wiredEthernet)
        let first = DispatchSemaphore(value: 0)
        let seen = LockedFlag()
        let gaveUp = LockedFlag()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let isUp = path.status == .satisfied
            let changed = self.lock.withLock { () -> Bool in
                defer { self.connected = isUp }
                return self.connected != isUp
            }
            if seen.setOnce() {
                first.signal()
                // Pierwsza ścieżka spóźniona ponad limit: migawka ze startu miała już wartość domyślną, więc to jest zmiana.
                if gaveUp.isSet { self.lock.withLock { self.onChange }?() }
            } else if changed {
                self.lock.withLock { self.onChange }?()
            }
        }
        lock.withLock {
            self.monitor = monitor
            self.onChange = onChange
        }
        monitor.start(queue: DispatchQueue(label: "pl.automate.lan"))
        // Pierwsza ścieżka przychodzi zaraz po starcie; bez niej `state()` zwróciłby „odłączony” dla działającego kabla.
        Self.awaitFirstPath(first, seen: seen, gaveUp: gaveUp, onChange: onChange)
    }

    public func stop() {
        let old = lock.withLock { () -> NWPathMonitor? in defer { monitor = nil; onChange = nil }; return monitor }
        old?.cancel()
    }
}

extension SystemLANProvider {
    /// Czeka najwyżej sekundę na pierwszą ścieżkę. Po przekroczeniu limitu ścieżka, która mogła przyjść w międzyczasie,
    /// zostaje zgłoszona osobno (asynchronicznie: `onChange` nie może wołać się synchronicznie ze `start`).
    static func awaitFirstPath(
        _ first: DispatchSemaphore, seen: LockedFlag, gaveUp: LockedFlag, onChange: @escaping @Sendable () -> Void
    ) {
        guard first.wait(timeout: .now() + 1) == .timedOut else { return }
        _ = gaveUp.setOnce()
        if seen.isSet { DispatchQueue.global().async { onChange() } }
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    /// `true` tylko przy pierwszym wywołaniu.
    func setOnce() -> Bool { lock.withLock { defer { value = true }; return !value } }
    var isSet: Bool { lock.withLock { value } }
}
