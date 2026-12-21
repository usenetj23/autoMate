import Foundation
import SystemConfiguration
import AutoMateCore

/// Produkcyjny dostawca oparty o SystemConfiguration.
///
/// - Lista usług VPN (typy `PPP`, `IPSec`, `VPN`) pochodzi z `SCPreferences`; zmiany listy
///   (dodanie/usunięcie połączenia w Ustawieniach) obsługuje callback `SCPreferences`.
/// - Status każdej usługi to `SCNetworkConnection` (push, bez pollingu).
/// - Mapowanie usługa → interfejs i `PrimaryInterface` to `SCDynamicStore`.
///
/// Cały stan zmienny jest dostępny wyłącznie z `queue`. Powiadomienia dla odbiorcy lecą
/// przez osobną kolejkę, żeby `snapshot()` (które synchronizuje się na `queue`) mogło być
/// bezpiecznie wołane z `onChange`.
public final class SystemVPNProvider: VPNConnectionProviding, @unchecked Sendable {
    private struct Entry {
        let name: String
        let kind: VPNKind
        let connection: SCNetworkConnection
    }

    private static let vpnInterfaceTypes: Set<String> = ["PPP", "IPSec", "VPN"]

    private let queue = DispatchQueue(label: "autoMate.vpn.system")
    /// Serialna: callbacki dla odbiorcy wykonują się w kolejności, w jakiej przyszły. Kolejka
    /// współbieżna pozwalałaby późniejszemu callbackowi wyprzedzić wcześniejszy i zostawić
    /// w store nieaktualny stan.
    private let notifyQueue = DispatchQueue(label: "autoMate.vpn.notify")
    private var preferences: SCPreferences?
    private var dynamicStore: SCDynamicStore?
    private var entries: [String: Entry] = [:]
    private var onChange: (@Sendable () -> Void)?

    public init() {}

    /// Obiekty SystemConfiguration trzymają dostawcę do własnego zwolnienia: callback zakolejkowany tuż przed `teardown` nie
    /// trafi na zwolniony obiekt. Cykl przerywa `teardown` (zdejmuje i zwalnia te obiekty).
    private static let retainInfo: @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer = { info in
        _ = Unmanaged<SystemVPNProvider>.fromOpaque(info).retain()
        return info
    }
    private static let releaseInfo: @convention(c) (UnsafeRawPointer) -> Void = { info in
        Unmanaged<SystemVPNProvider>.fromOpaque(info).release()
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        try queue.sync {
            teardown()                                   // ponowne start() nie zostawia starej sesji
            let info = Unmanaged.passUnretained(self).toOpaque()

            var prefsContext = SCPreferencesContext(
                version: 0, info: info, retain: Self.retainInfo, release: Self.releaseInfo, copyDescription: nil)
            guard let preferences = SCPreferencesCreate(nil, "autoMate.vpn" as CFString, nil),
                  SCPreferencesSetCallback(preferences, { _, _, info in
                      guard let info else { return }
                      Unmanaged<SystemVPNProvider>.fromOpaque(info).takeUnretainedValue().servicesChanged()
                  }, &prefsContext)
            else { throw SourceError.unavailable("SCPreferences") }

            var storeContext = SCDynamicStoreContext(
                version: 0, info: info, retain: Self.retainInfo, release: Self.releaseInfo, copyDescription: nil)
            guard let store = SCDynamicStoreCreate(nil, "autoMate.vpn" as CFString, { _, _, info in
                      guard let info else { return }
                      Unmanaged<SystemVPNProvider>.fromOpaque(info).takeUnretainedValue().notify()
                  }, &storeContext),
                  SCDynamicStoreSetNotificationKeys(
                      store,
                      ["State:/Network/Global/IPv4"] as CFArray,
                      ["State:/Network/Service/.*/IPv4"] as CFArray)
            else { throw SourceError.unavailable("SCDynamicStore") }

            // Planowanie na kolejce na końcu, żeby nieudany start nie zostawił zaplanowanego
            // obiektu, który wciąż trzyma `info` wskazujące na `self`.
            guard SCPreferencesSetDispatchQueue(preferences, queue) else {
                throw SourceError.unavailable("SCPreferences queue")
            }
            guard SCDynamicStoreSetDispatchQueue(store, queue) else {
                SCPreferencesSetDispatchQueue(preferences, nil)
                throw SourceError.unavailable("SCDynamicStore queue")
            }

            self.preferences = preferences
            self.dynamicStore = store
            self.onChange = onChange
            reloadServices()
        }
    }

    /// Idempotentne; bezpieczne także po nieudanym `start`.
    public func stop() {
        queue.sync { teardown() }
    }

    /// Zdejmuje wszystkie zaplanowane obiekty SystemConfiguration. Wołać tylko na `queue`.
    private func teardown() {
        if let preferences {
            SCPreferencesSetDispatchQueue(preferences, nil)
        }
        if let dynamicStore {
            SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
        }
        entries.values.forEach { SCNetworkConnectionSetDispatchQueue($0.connection, nil) }
        entries = [:]
        preferences = nil
        dynamicStore = nil
        onChange = nil
    }

    public func snapshot() -> VPNSnapshot {
        queue.sync {
            let services = entries.map { id, entry in
                VPNServiceStatus(
                    id: id,
                    name: entry.name,
                    kind: entry.kind,
                    state: Self.state(of: entry.connection),
                    interface: interface(of: entry.connection) ?? interface(ofService: id)
                )
            }.sorted { $0.name < $1.name }
            return VPNSnapshot(services: services, primaryInterface: primaryInterface())
        }
    }

    // MARK: - Wywoływane na `queue`

    private func servicesChanged() {
        if let preferences { SCPreferencesSynchronize(preferences) }
        reloadServices()
        notify()
    }

    private func reloadServices() {
        guard let preferences,
              let all = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else { return }

        var next: [String: Entry] = [:]
        for service in all {
            guard let id = SCNetworkServiceGetServiceID(service) as String?,
                  let name = SCNetworkServiceGetName(service) as String?,
                  let interface = SCNetworkServiceGetInterface(service),
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
                  Self.vpnInterfaceTypes.contains(type)
            else { continue }

            let subtype = SCNetworkInterfaceGetInterface(interface)
                .flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            let kind = VPNKind(interfaceType: type, subtype: subtype)

            if let existing = entries[id] {
                next[id] = Entry(name: name, kind: kind, connection: existing.connection)
            } else if let connection = makeConnection(serviceID: id) {
                next[id] = Entry(name: name, kind: kind, connection: connection)
            }
        }

        for (id, old) in entries where next[id] == nil {
            SCNetworkConnectionSetDispatchQueue(old.connection, nil)
        }
        entries = next
    }

    private func makeConnection(serviceID: String) -> SCNetworkConnection? {
        var context = SCNetworkConnectionContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: Self.retainInfo, release: Self.releaseInfo, copyDescription: nil)
        guard let connection = SCNetworkConnectionCreateWithServiceID(nil, serviceID as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<SystemVPNProvider>.fromOpaque(info).takeUnretainedValue().notify()
        }, &context) else { return nil }
        // Połączenie, które nie może powiadamiać, dawałoby po cichu nieaktualny stan — pomijamy je.
        guard SCNetworkConnectionSetDispatchQueue(connection, queue) else { return nil }
        return connection
    }

    /// Nazwa interfejsu z rozszerzonego statusu połączenia (`IPv4/InterfaceName`).
    /// Działa dla L2TP (`ppp0`) i WireGuarda (`utunN`). Dla WireGuarda klucz
    /// `State:/Network/Service/<id>/IPv4` w SCDynamicStore nie istnieje, więc to źródło główne.
    private func interface(of connection: SCNetworkConnection) -> String? {
        guard let status = SCNetworkConnectionCopyExtendedStatus(connection) as? [String: Any],
              let ipv4 = status["IPv4"] as? [String: Any]
        else { return nil }
        return ipv4["InterfaceName"] as? String
    }

    /// Zapas: mapowanie przez SCDynamicStore (istnieje dla usług PPP).
    private func interface(ofService id: String) -> String? {
        guard let dynamicStore,
              let ipv4 = SCDynamicStoreCopyValue(dynamicStore, "State:/Network/Service/\(id)/IPv4" as CFString)
                  as? [String: Any]
        else { return nil }
        return ipv4["InterfaceName"] as? String
    }

    private func primaryInterface() -> String? {
        guard let dynamicStore,
              let global = SCDynamicStoreCopyValue(dynamicStore, "State:/Network/Global/IPv4" as CFString)
                  as? [String: Any]
        else { return nil }
        return global["PrimaryInterface"] as? String
    }

    /// Powiadamia odbiorcę poza `queue` (patrz komentarz klasy), na kolejce serialnej.
    private func notify() {
        guard let callback = onChange else { return }
        notifyQueue.async { callback() }
    }

    private static func state(of connection: SCNetworkConnection) -> VPNConnectionState {
        switch SCNetworkConnectionGetStatus(connection) {
        case .connected: .connected
        case .connecting: .connecting
        case .disconnecting: .disconnecting
        case .disconnected, .invalid: .disconnected
        @unknown default: .disconnected
        }
    }
}
