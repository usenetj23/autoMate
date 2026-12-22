import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

/// Dane z systemu potrzebne edytorowi (listy do wyboru). Za protokołem, żeby modele
/// widoków były testowalne bez prawdziwego macOS.
public protocol SystemCatalog: Sendable {
    /// Rzuca, gdy systemu VPN nie da się odczytać (lista nie jest wtedy „pusta”, tylko nieznana).
    func vpnServices() async throws -> [VPNServiceStatus]
    /// Rzuca `SourceError.denied(.calendars)`, gdy brak zgody na kalendarze.
    func calendars() async throws -> [CalendarInfo]
    func events(from: Date, to: Date) async throws -> [CalendarEvent]
    /// Listy Przypomnień. Rzuca `SourceError.denied(.reminders)`, gdy brak zgody.
    func reminderLists() async throws -> [NamedRef]
    /// Aplikacje: `id` = bundle id.
    func applications() async -> [NamedRef]
    /// Sparowane urządzenia Bluetooth: `id` = adres.
    func bluetoothDevices() async -> [NamedRef]
    func shortcuts() async throws -> [ShortcutInfo]
    /// Monitory podłączone teraz: `id` = UUID wyświetlacza.
    func monitors() async -> [NamedRef]
    /// Urządzenia USB podłączone teraz (`id` = `vendor:product[:serial]`).
    func usbDevices() async -> [NamedRef]
    /// Wolumeny zewnętrzne i sieciowe zamontowane teraz (`id` = UUID albo ścieżka).
    func volumes() async -> [NamedRef]
    /// Kamery (`id` = UID urządzenia), także wirtualne.
    func cameras() async -> [NamedRef]
    /// Urządzenia wyjścia audio (`id` = UID).
    func audioOutputs() async -> [NamedRef]
    /// Głosy do czytania na głos (`id` = nazwa dla `say -v`, `name` = nazwa z językiem); polskie najpierw.
    func speechVoices() async -> [NamedRef]
    /// Znane sieci Wi-Fi (`id` = `name` = SSID).
    func wifiNetworks() async -> [NamedRef]
    /// Ostatnia znana lokalizacja (do podglądu godzin słońca); `nil`, gdy jej jeszcze nie ma.
    func sunCoordinate() async -> Coordinate?
    /// Czy użytkownik odmówił zgody (Dostępność, Bluetooth); nie wywołuje monitu.
    func isDenied(_ permission: Permission) async -> Bool
    /// Jednorazowe skanowanie urządzeń Bluetooth LE w pobliżu (kilka sekund). Rzuca z opisem po polsku.
    func scanNearbyBluetooth() async throws -> [BLEFound]
}

extension SystemCatalog {
    public func reminderLists() async throws -> [NamedRef] { [] }
    public func monitors() async -> [NamedRef] { [] }
    public func usbDevices() async -> [NamedRef] { [] }
    public func volumes() async -> [NamedRef] { [] }
    public func cameras() async -> [NamedRef] { [] }
    public func wifiNetworks() async -> [NamedRef] { [] }
    public func audioOutputs() async -> [NamedRef] { [] }
    public func speechVoices() async -> [NamedRef] { [] }
    public func sunCoordinate() async -> Coordinate? { nil }
    public func isDenied(_ permission: Permission) async -> Bool { false }
    public func scanNearbyBluetooth() async throws -> [BLEFound] { [] }
}

/// Komunikat błędu dla użytkownika (po polsku, z opisem zamiast surowego `\(error)`).
func userMessage(_ error: any Error, prefix: String) -> String {
    let detail: String
    if let localized = error as? LocalizedError, let text = localized.errorDescription {
        detail = text
    } else if let fileError = error as? TriggerFileError {
        detail = fileError.description
    } else {
        detail = error.localizedDescription
    }
    return "\(prefix): \(detail)"
}
