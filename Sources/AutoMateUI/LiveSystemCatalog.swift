import AppKit
import ApplicationServices
import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import CoreBluetooth
import Intents
import Foundation

/// Produkcyjny katalog: dostawcy systemowi i `ShortcutCatalog`. Bez testów jednostkowych (kod systemowy).
/// Wszystkie metody są nieizolowane, więc
/// praca (skanowanie dysku, SystemConfiguration) nie blokuje głównego aktora.
public struct LiveSystemCatalog: SystemCatalog {
    private let calendarProvider: any CalendarEventProviding
    private let bluetoothProvider: any BluetoothProviding
    private let shortcutCatalog: ShortcutCatalog

    public init(
        calendarProvider: any CalendarEventProviding = EventKitCalendarProvider(),
        bluetoothProvider: any BluetoothProviding = SystemBluetoothProvider(),
        shortcutCatalog: ShortcutCatalog = ShortcutCatalog()
    ) {
        self.calendarProvider = calendarProvider
        self.bluetoothProvider = bluetoothProvider
        self.shortcutCatalog = shortcutCatalog
    }

    public func vpnServices() async throws -> [VPNServiceStatus] {
        // Dostawca ładuje usługi dopiero w `start`; jednorazowy odczyt bez nasłuchu. `snapshot()` robi
        // `queue.sync`, więc praca idzie poza pulę kooperacyjną.
        try await Self.offPool {
            let provider = SystemVPNProvider()
            try provider.start {}
            defer { provider.stop() }
            return provider.snapshot().services
        }
    }

    public func calendars() async throws -> [CalendarInfo] {
        try await calendarProvider.requestAccess()
        return calendarProvider.calendars()
    }

    public func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        try await calendarProvider.requestAccess()
        return calendarProvider.events(from: from, to: to)
    }

    public func reminderLists() async throws -> [NamedRef] {
        let provider = EventKitReminderProvider()
        try await provider.requestAccess()
        return provider.lists().map { NamedRef(id: $0.id, name: $0.name) }
    }

    public func usbDevices() async -> [NamedRef] {
        await Self.offPool { SystemUSBProvider.connected().map { NamedRef(id: $0.id, name: $0.name) } }
    }

    public func volumes() async -> [NamedRef] {
        await Self.offPool { SystemVolumeProvider.mounted().map { NamedRef(id: $0.id, name: $0.name) } }
    }

    public func speechVoices() async -> [NamedRef] {
        await Self.offPool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", "?"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let voices = SpeechVoiceList.sorted(SpeechVoiceList.parse(String(decoding: data, as: UTF8.self)))
            return voices.map { NamedRef(id: $0.name, name: "\($0.name) (\($0.language))") }
        }
    }

    public func cameras() async -> [NamedRef] {
        await Self.offPool { SystemCameraProvider.devices().map { NamedRef(id: $0.id, name: $0.name) } }
    }

    public func wifiNetworks() async -> [NamedRef] {
        await Self.offPool { SystemWiFiProvider.knownNetworks().map { NamedRef(id: $0, name: $0) } }
    }

    public func audioOutputs() async -> [NamedRef] {
        await Self.offPool { SystemAudioProvider.outputDevices().map { NamedRef(id: $0.uid, name: $0.name) } }
    }

    public func sunCoordinate() async -> Coordinate? { LocationService.shared.box.coordinate }

    /// Własny skaner na czas skanowania (niezależny od skanera demona); pierwszy raz może pokazać monit o zgodę.
    public func scanNearbyBluetooth() async throws -> [BLEFound] {
        do {
            return try await BLEDiscovery.scan(with: SystemBLEScanner())
        } catch SourceError.denied {
            throw BLEScanError(message: L("Brak zgody na Bluetooth. Zezwól w zakładce Uprawnienia."))
        } catch SourceError.unavailable(let reason) {
            // Najczęściej „oczekiwanie na zgodę”: system dopiero pokazuje monit, a skaner jest zwalniany po skanowaniu.
            throw BLEScanError(message: L("Skanowanie niedostępne (\(reason)). Zezwól na Bluetooth w oknie systemu i kliknij „Skanuj w pobliżu” jeszcze raz."))
        }
    }

    public func monitors() async -> [NamedRef] {
        await Self.offPool { SystemMonitorProvider.connected().map { NamedRef(id: $0.id, name: $0.name) } }
    }

    public func applications() async -> [NamedRef] {
        await Self.offPool { Self.scanApplications() }
    }

    private static func scanApplications() -> [NamedRef] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/System/Applications", home + "/Applications"]
        var found: [String: String] = [:]  // bundle id → nazwa
        for root in roots {
            for directory in [root, root + "/Utilities"] {
                for (id, name) in Self.bundles(in: directory) where found[id] == nil { found[id] = name }
            }
        }
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, found[id] == nil,
                  let name = app.localizedName, !name.isEmpty else { continue }
            found[id] = name
        }
        return found.map { NamedRef(id: $0.key, name: $0.value) }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    public func bluetoothDevices() async -> [NamedRef] {
        bluetoothProvider.pairedDevices().map { NamedRef(id: $0.address, name: $0.name ?? $0.address) }
    }

    public func shortcuts() async throws -> [ShortcutInfo] {
        try await shortcutCatalog.list()
    }

    /// Tylko odczyt stanu zgody, bez monitu (monit pokazuje źródło, gdy wymaga go włączony wyzwalacz).
    public func isDenied(_ permission: Permission) async -> Bool {
        switch permission {
        case .accessibility: !AXIsProcessTrusted()
        case .bluetooth: [.denied, .restricted].contains(CBManager.authorization)
        case .location: LocationService.shared.authorization == .denied
        case .focus: [.denied, .restricted].contains(INFocusStatusCenter.default.authorizationStatus)
        case .fullDiskAccess: !LivePermissionCatalog.hasFullDiskAccess()
        default: false
        }
    }

    // MARK: -

    /// Blokującą pracę (dysk, `queue.sync`) uruchamia na wątku GCD, nie na puli kooperacyjnej.
    private static func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    private static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    /// Pakiety `.app` bezpośrednio w katalogu (jeden poziom): bundle id i nazwa.
    private static func bundles(in directory: String) -> [(String, String)] {
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { $0.pathExtension == "app" }.compactMap { appURL in
            guard let bundle = Bundle(url: appURL), let id = bundle.bundleIdentifier else { return nil }
            let info = bundle.infoDictionary ?? [:]
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                ?? appURL.deletingPathExtension().lastPathComponent
            return (id, name)
        }
    }
}
