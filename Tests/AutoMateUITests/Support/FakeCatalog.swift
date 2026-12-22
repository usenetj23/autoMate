import AutoMateActions
import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

@testable import AutoMateUI

/// Rejestr wywołań katalogu (nazwy metod).
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    var calls: Set<String> { lock.withLock { Set(names) } }
}

struct FakeCatalogError: Error, Equatable {}

/// Katalog z ustalonymi danymi; każda lista może zamiast tego rzucić błąd.
struct FakeCatalog: SystemCatalog {
    var vpn: [VPNServiceStatus] = []
    var vpnFailure: (any Error)?
    var calendarList: Result<[CalendarInfo], any Error> = .success([])
    var eventList: Result<[CalendarEvent], any Error> = .success([])
    var reminderResult: Result<[NamedRef], any Error> = .success([])
    var apps: [NamedRef] = []
    var devices: [NamedRef] = []
    var monitorList: [NamedRef] = []
    var usbList: [NamedRef] = []
    var volumeList: [NamedRef] = []
    var cameraList: [NamedRef] = []
    var wifiList: [NamedRef] = []
    var audioOutputList: [NamedRef] = []
    var voiceList: [NamedRef] = []
    var coordinate: Coordinate?
    let log = CallLog()
    var shortcutList: Result<[ShortcutInfo], any Error> = .success([])
    var denied: Set<Permission> = []
    var nearby: Result<[BLEFound], any Error> = .success([])

    func vpnServices() async throws -> [VPNServiceStatus] {
        log.add("vpn")
        if let vpnFailure { throw vpnFailure }
        return vpn
    }
    func calendars() async throws -> [CalendarInfo] { log.add("calendars"); return try calendarList.get() }
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { log.add("events"); return try eventList.get() }
    func reminderLists() async throws -> [NamedRef] { log.add("reminders"); return try reminderResult.get() }
    func applications() async -> [NamedRef] { log.add("apps"); return apps }
    func bluetoothDevices() async -> [NamedRef] { log.add("devices"); return devices }
    func monitors() async -> [NamedRef] { log.add("monitors"); return monitorList }
    func usbDevices() async -> [NamedRef] { log.add("usb"); return usbList }
    func volumes() async -> [NamedRef] { log.add("volumes"); return volumeList }
    func cameras() async -> [NamedRef] { log.add("cameras"); return cameraList }
    func wifiNetworks() async -> [NamedRef] { log.add("wifi"); return wifiList }
    func speechVoices() async -> [NamedRef] { voiceList }
    func audioOutputs() async -> [NamedRef] { log.add("outputs"); return audioOutputList }
    func sunCoordinate() async -> Coordinate? { log.add("coordinate"); return coordinate }
    func shortcuts() async throws -> [ShortcutInfo] { log.add("shortcuts"); return try shortcutList.get() }

    func isDenied(_ permission: Permission) async -> Bool { denied.contains(permission) }
    func scanNearbyBluetooth() async throws -> [BLEFound] { log.add("scan"); return try nearby.get() }

    /// Cztery wydarzenia z makiety, w dniu `day` o 9:00, 10:00, 11:00 i 17:30.
    static func mockupEvents(day: Date) -> [CalendarEvent] {
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        return [
            CalendarEvent(id: "1", title: "Praca — przegląd linii 3", start: at(9), end: at(10), calendar: "Praca"),
            CalendarEvent(id: "2", title: "Daily standup", start: at(10), end: at(10, 15), calendar: "Praca"),
            CalendarEvent(id: "3", title: "Praca — audyt OT", start: at(17, 30), end: at(18, 30), calendar: "Praca"),
            CalendarEvent(id: "4", title: "1:1 z kierownikiem", start: at(11), end: at(11, 30), calendar: "Praca"),
        ]
    }
}
