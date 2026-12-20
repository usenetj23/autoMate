import AppIntents
import AutoMateApp
import AutoMateCore
import Foundation

// Typowane wyjścia akcji Skrótów: encje z właściwościami (w „Jeśli” i w „Pobierz właściwość” widać listę pól, jak przy „Bieżąca sieć VPN”),
// enumy z gotową listą wartości oraz parametry wybierane z listy zamiast wpisywania tekstu.

// MARK: - Odczyt stanu

extension Intents {
    /// Kilka kluczy naraz; brakujące (źródło niedostępne, brak zgody) po prostu nie występują w wyniku.
    static func snapshot(_ keys: [String]) async throws -> [String: StateValue] {
        guard let query = IntentBridge.shared.query else { throw AutoMateIntentError.unavailable }
        return await query(Set(keys))
    }

    static func choices(_ kind: IntentChoiceKind) async -> [IntentChoice] { await IntentBridge.shared.choices?.choices(kind) ?? [] }
}

private extension Dictionary where Key == String, Value == StateValue {
    func bool(_ key: String) -> Bool? { if case .bool(let b)? = self[key] { b } else { nil } }
    func int(_ key: String) -> Int? {
        switch self[key] { case .int(let i)?: i; case .double(let d)?: Int(d.rounded()); default: nil }
    }
    func double(_ key: String) -> Double? {
        switch self[key] { case .double(let d)?: d; case .int(let i)?: Double(i); default: nil }
    }
    func string(_ key: String) -> String? { if case .string(let s)? = self[key] { s } else { nil } }
    func set(_ key: String) -> Set<String> { if case .set(let s)? = self[key] { s } else { [] } }
}

// MARK: - Enumy

@available(macOS 14.0, *)
enum PowerSourceOption: String, AppEnum {
    case ac, battery, ups
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Źródło zasilania")
    static let caseDisplayRepresentations: [PowerSourceOption: DisplayRepresentation] = [
        .ac: "Zasilacz", .battery: "Bateria", .ups: "UPS",
    ]
}

@available(macOS 14.0, *)
enum ThermalLevelOption: String, AppEnum {
    case nominal, elevated, high, critical
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Obciążenie termiczne")
    static let caseDisplayRepresentations: [ThermalLevelOption: DisplayRepresentation] = [
        .nominal: "Normalne", .elevated: "Podwyższone", .high: "Wysokie", .critical: "Krytyczne",
    ]
    init(level: Int) { self = [0: .nominal, 1: .elevated, 2: .high][level] ?? .critical }
}

@available(macOS 14.0, *)
enum MemoryPressureOption: String, AppEnum {
    case normal, warning, critical
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Presja pamięci")
    static let caseDisplayRepresentations: [MemoryPressureOption: DisplayRepresentation] = [
        .normal: "Normalna", .warning: "Ostrzeżenie", .critical: "Krytyczna",
    ]
    init(level: Int) { self = [0: .normal, 1: .warning][level] ?? .critical }
}

@available(macOS 14.0, *)
enum AudioOutputKindOption: String, AppEnum {
    case headphones, bluetooth, airplay, usb, builtin, other
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Rodzaj wyjścia audio")
    static let caseDisplayRepresentations: [AudioOutputKindOption: DisplayRepresentation] = [
        .headphones: "Słuchawki (gniazdo)", .bluetooth: "Bluetooth", .airplay: "AirPlay", .usb: "USB", .builtin: "Wbudowane", .other: "Inne",
    ]
}

@available(macOS 14.0, *)
enum UsbCategoryOption: String, AppEnum {
    case keyboard, mouse, storage, camera, audio, phone, printer, other
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Rodzaj urządzenia USB")
    static let caseDisplayRepresentations: [UsbCategoryOption: DisplayRepresentation] = [
        .keyboard: "Klawiatura", .mouse: "Mysz", .storage: "Pamięć masowa", .camera: "Kamera", .audio: "Audio", .phone: "Telefon",
        .printer: "Drukarka", .other: "Inne",
    ]
}

// MARK: - Stan zasilania

@available(macOS 14.0, *)
struct PowerStateEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stan zasilania")
    static let defaultQuery = PowerStateQuery()
    var id: String { "power" }
    @Property(title: "Źródło zasilania") var source: PowerSourceOption
    @Property(title: "Na baterii") var onBattery: Bool
    @Property(title: "Ładowanie") var charging: Bool
    @Property(title: "Poziom baterii (%)") var level: Int
    @Property(title: "Tryb niskiego zużycia") var lowPowerMode: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Zasilanie: \(source.rawValue), \(level)%") }

    init(source: PowerSourceOption, onBattery: Bool, charging: Bool, level: Int, lowPowerMode: Bool) {
        self.source = source; self.onBattery = onBattery; self.charging = charging; self.level = level; self.lowPowerMode = lowPowerMode
    }

    static func current() async throws -> PowerStateEntity {
        let s = try await Intents.snapshot(["power.source", "power.on_battery", "power.charging", "power.battery_level", "power.low_power_mode"])
        return PowerStateEntity(
            source: PowerSourceOption(rawValue: s.string("power.source") ?? "ac") ?? .ac, onBattery: s.bool("power.on_battery") ?? false,
            charging: s.bool("power.charging") ?? false, level: s.int("power.battery_level") ?? 100, lowPowerMode: s.bool("power.low_power_mode") ?? false)
    }
}

@available(macOS 14.0, *)
struct PowerStateQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [PowerStateEntity] { try await suggestedEntities() }
    func suggestedEntities() async throws -> [PowerStateEntity] { [try await PowerStateEntity.current()] }
}

@available(macOS 14.0, *)
struct GetPowerStateIntent: AppIntent {
    static let title: LocalizedStringResource = "Stan zasilania"
    static let description = IntentDescription("Źródło zasilania, bateria, ładowanie i tryb niskiego zużycia w jednym wyniku (wybierz właściwość w „Pobierz”).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<PowerStateEntity> { .result(value: try await PowerStateEntity.current()) }
}

// MARK: - Stan sieci

@available(macOS 14.0, *)
struct NetworkStateEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stan sieci")
    static let defaultQuery = NetworkStateQuery()
    var id: String { "network" }
    @Property(title: "Internet dostępny") var internet: Bool
    @Property(title: "Wi-Fi aktywne") var wifi: Bool
    @Property(title: "Ethernet aktywny") var ethernet: Bool
    @Property(title: "Sieć komórkowa aktywna") var cellular: Bool
    @Property(title: "Nazwa sieci Wi-Fi") var ssid: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: internet ? "Internet: tak" : "Internet: nie") }

    init(internet: Bool, wifi: Bool, ethernet: Bool, cellular: Bool, ssid: String) {
        self.internet = internet; self.wifi = wifi; self.ethernet = ethernet; self.cellular = cellular; self.ssid = ssid
    }

    static func current() async throws -> NetworkStateEntity {
        let s = try await Intents.snapshot(["net.internet", "net.wifi", "net.ethernet", "net.cellular", "wifi.ssid"])
        return NetworkStateEntity(internet: s.bool("net.internet") ?? false, wifi: s.bool("net.wifi") ?? false, ethernet: s.bool("net.ethernet") ?? false,
                                  cellular: s.bool("net.cellular") ?? false, ssid: s.string("wifi.ssid") ?? "")
    }
}

@available(macOS 14.0, *)
struct NetworkStateQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [NetworkStateEntity] { try await suggestedEntities() }
    func suggestedEntities() async throws -> [NetworkStateEntity] { [try await NetworkStateEntity.current()] }
}

@available(macOS 14.0, *)
struct GetNetworkStateIntent: AppIntent {
    static let title: LocalizedStringResource = "Stan sieci"
    static let description = IntentDescription("Internet, Wi-Fi, Ethernet, sieć komórkowa i nazwa sieci Wi-Fi w jednym wyniku.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<NetworkStateEntity> { .result(value: try await NetworkStateEntity.current()) }
}

// MARK: - Obciążenie systemu

@available(macOS 14.0, *)
struct SystemLoadEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Obciążenie systemu")
    static let defaultQuery = SystemLoadQuery()
    var id: String { "load" }
    @Property(title: "Wolna pamięć (%)") var freeMemoryPercent: Int
    @Property(title: "Wolne miejsce na dysku (GB)") var freeDiskGB: Double
    @Property(title: "Obciążenie termiczne") var thermal: ThermalLevelOption
    @Property(title: "Presja pamięci") var memoryPressure: MemoryPressureOption
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Pamięć wolna: \(freeMemoryPercent)%") }

    init(freeMemoryPercent: Int, freeDiskGB: Double, thermal: ThermalLevelOption, memoryPressure: MemoryPressureOption) {
        self.freeMemoryPercent = freeMemoryPercent; self.freeDiskGB = freeDiskGB; self.thermal = thermal; self.memoryPressure = memoryPressure
    }

    static func current() async throws -> SystemLoadEntity {
        let s = try await Intents.snapshot(["resource.memory_free_percent", "resource.disk_free_gb", "system.thermal", "system.memory_pressure"])
        return SystemLoadEntity(freeMemoryPercent: s.int("resource.memory_free_percent") ?? 0, freeDiskGB: s.double("resource.disk_free_gb") ?? 0,
                                thermal: ThermalLevelOption(level: s.int("system.thermal") ?? 0), memoryPressure: MemoryPressureOption(level: s.int("system.memory_pressure") ?? 0))
    }
}

@available(macOS 14.0, *)
struct SystemLoadQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SystemLoadEntity] { try await suggestedEntities() }
    func suggestedEntities() async throws -> [SystemLoadEntity] { [try await SystemLoadEntity.current()] }
}

@available(macOS 14.0, *)
struct GetSystemLoadIntent: AppIntent {
    static let title: LocalizedStringResource = "Obciążenie systemu"
    static let description = IntentDescription("Wolna pamięć i dysk, obciążenie termiczne i presja pamięci jako wartości do wyboru z listy.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<SystemLoadEntity> { .result(value: try await SystemLoadEntity.current()) }
}

// MARK: - Intermezzo

@available(macOS 14.0, *)
struct IntermezzoStateEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stan Intermezzo")
    static let defaultQuery = IntermezzoStateQuery()
    var id: String { "intermezzo" }
    @Property(title: "Działa") var running: Bool
    @Property(title: "Timer") var timer: String
    @Property(title: "Trwa przerwa") var onBreak: Bool
    @Property(title: "Spotkanie") var inMeeting: Bool
    @Property(title: "Strefa pracy") var inWorkZone: Bool
    @Property(title: "Skupienie") var focusActive: Bool
    @Property(title: "Poza komputerem") var away: Bool
    @Property(title: "Czuwanie") var keepAwake: Bool
    @Property(title: "Następna przerwa") var nextBreak: String
    @Property(title: "Rodzaj trwającej przerwy") var breakKind: String
    @Property(title: "Sekundy do następnej przerwy") var secondsUntilNextBreak: Int
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Intermezzo: \(timer)") }

    init(running: Bool, timer: String, onBreak: Bool, inMeeting: Bool, inWorkZone: Bool, focusActive: Bool, away: Bool, keepAwake: Bool, nextBreak: String, breakKind: String, secondsUntilNextBreak: Int) {
        self.breakKind = breakKind; self.secondsUntilNextBreak = secondsUntilNextBreak
        self.running = running; self.timer = timer; self.onBreak = onBreak; self.inMeeting = inMeeting; self.inWorkZone = inWorkZone
        self.focusActive = focusActive; self.away = away; self.keepAwake = keepAwake; self.nextBreak = nextBreak
    }

    static func current() async throws -> IntermezzoStateEntity {
        let s = try await Intents.snapshot(["intermezzo.running", "intermezzo.timer", "intermezzo.break", "intermezzo.meeting", "intermezzo.work_zone",
                                            "intermezzo.focus", "intermezzo.away", "intermezzo.keep_awake", "intermezzo.next_break", "intermezzo.awake",
                                            "intermezzo.break_kind", "intermezzo.next_break_at"])
        var seconds = -1                                                       // jak w Intermezzo: -1, gdy timer nie odlicza
        if case .date(let next)? = s["intermezzo.next_break_at"] { seconds = max(0, Int(next.timeIntervalSinceNow)) }
        return IntermezzoStateEntity(
            running: s.bool("intermezzo.running") ?? false, timer: s.string("intermezzo.timer") ?? "", onBreak: s.bool("intermezzo.break") ?? false,
            inMeeting: s.bool("intermezzo.meeting") ?? false, inWorkZone: s.bool("intermezzo.work_zone") ?? false, focusActive: s.bool("intermezzo.focus") ?? false,
            away: s.bool("intermezzo.away") ?? false, keepAwake: s.bool("intermezzo.keep_awake") ?? s.bool("intermezzo.awake") ?? false, nextBreak: s.string("intermezzo.next_break") ?? "",
            breakKind: s.string("intermezzo.break_kind") ?? "", secondsUntilNextBreak: seconds)
    }
}

@available(macOS 14.0, *)
struct IntermezzoStateQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [IntermezzoStateEntity] { try await suggestedEntities() }
    func suggestedEntities() async throws -> [IntermezzoStateEntity] { [try await IntermezzoStateEntity.current()] }
}

@available(macOS 14.0, *)
struct GetIntermezzoStateIntent: AppIntent {
    static let title: LocalizedStringResource = "Stan Intermezzo"
    static let description = IntentDescription("Timer, przerwa, spotkanie, strefa pracy, skupienie i czuwanie z Intermezzo (wymaga publikowania stanu w Intermezzo).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<IntermezzoStateEntity> { .result(value: try await IntermezzoStateEntity.current()) }
}

// MARK: - VPN (wybór z listy)

@available(macOS 14.0, *)
struct VPNEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "VPN")
    static let defaultQuery = VPNQuery()
    var id: String
    @Property(title: "Nazwa") var name: String
    @Property(title: "Połączono") var connected: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name), subtitle: connected ? "połączony" : "rozłączony") }

    init(id: String, name: String, connected: Bool) { self.id = id; self.name = name; self.connected = connected }

    static func all() async throws -> [VPNEntity] {
        let active = try await Intents.snapshot(["vpn.active"]).set("vpn.active")
        return await Intents.choices(.vpn).map { VPNEntity(id: $0.id, name: $0.name, connected: active.contains($0.name)) }
    }
}

@available(macOS 14.0, *)
struct VPNQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [VPNEntity] { try await VPNEntity.all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [VPNEntity] { try await VPNEntity.all() }
}

@available(macOS 14.0, *)
struct GetVPNsIntent: AppIntent {
    static let title: LocalizedStringResource = "Lista VPN"
    static let description = IntentDescription("Skonfigurowane połączenia VPN z właściwościami (nazwa, połączono).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[VPNEntity]> { .result(value: try await VPNEntity.all()) }
}

@available(macOS 14.0, *)
struct IsVPNConnectedIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy wybrany VPN jest połączony"
    static let description = IntentDescription("Zwraca Tak, gdy wskazany VPN (wybrany z listy) jest połączony.", categoryName: "autoMate")
    @Parameter(title: "VPN") var vpn: VPNEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy \(\.$vpn) jest połączony") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let active = try await Intents.snapshot(["vpn.active"]).set("vpn.active")
        return .result(value: active.contains(vpn.name))
    }
}

// MARK: - Bluetooth (wybór z listy)

@available(macOS 14.0, *)
struct BluetoothDeviceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Urządzenie Bluetooth")
    static let defaultQuery = BluetoothDeviceQuery()
    var id: String
    @Property(title: "Nazwa") var name: String
    @Property(title: "Adres") var address: String
    @Property(title: "Połączone") var connected: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name), subtitle: connected ? "połączone" : "niepołączone") }

    init(id: String, name: String, connected: Bool) { self.id = id; self.name = name; self.address = id; self.connected = connected }

    static func all() async throws -> [BluetoothDeviceEntity] {
        let connected = try await Intents.snapshot(["bluetooth.addresses"]).set("bluetooth.addresses")
        return await Intents.choices(.bluetooth).map { BluetoothDeviceEntity(id: $0.id, name: $0.name, connected: connected.contains($0.id)) }
    }
}

@available(macOS 14.0, *)
struct BluetoothDeviceQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [BluetoothDeviceEntity] { try await BluetoothDeviceEntity.all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [BluetoothDeviceEntity] { try await BluetoothDeviceEntity.all() }
}

@available(macOS 14.0, *)
struct GetBluetoothDeviceListIntent: AppIntent {
    static let title: LocalizedStringResource = "Sparowane urządzenia Bluetooth"
    static let description = IntentDescription("Sparowane urządzenia z właściwościami (nazwa, adres, połączone).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[BluetoothDeviceEntity]> { .result(value: try await BluetoothDeviceEntity.all()) }
}

@available(macOS 14.0, *)
struct IsBluetoothDeviceConnectedIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy wybrane urządzenie Bluetooth jest połączone"
    static let description = IntentDescription("Zwraca Tak, gdy wskazane urządzenie (wybrane z listy sparowanych) jest połączone.", categoryName: "autoMate")
    @Parameter(title: "Urządzenie") var device: BluetoothDeviceEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy \(\.$device) jest połączone") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await Intents.snapshot(["bluetooth.addresses"]).set("bluetooth.addresses").contains(device.id))
    }
}

// MARK: - USB (wybór z listy)

@available(macOS 14.0, *)
struct USBDeviceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Urządzenie USB")
    static let defaultQuery = USBDeviceQuery()
    var id: String
    @Property(title: "Nazwa") var name: String
    @Property(title: "Rodzaj") var category: UsbCategoryOption
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name)) }

    init(id: String, name: String, category: UsbCategoryOption) { self.id = id; self.name = name; self.category = category }

    static func connected() async throws -> [USBDeviceEntity] {
        try await Intents.snapshot(["usb.devices"]).set("usb.devices").sorted().map { item in
            let parts = item.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let category = parts.count > 2 ? parts[2].split(separator: ",").first.flatMap { UsbCategoryOption(rawValue: String($0)) } : nil
            return USBDeviceEntity(id: parts[0], name: parts.count > 1 ? parts[1] : parts[0], category: category ?? .other)
        }
    }
}

@available(macOS 14.0, *)
struct USBDeviceQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [USBDeviceEntity] { try await USBDeviceEntity.connected().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [USBDeviceEntity] { try await USBDeviceEntity.connected() }
}

@available(macOS 14.0, *)
struct GetUSBDeviceListIntent: AppIntent {
    static let title: LocalizedStringResource = "Podłączone urządzenia USB (szczegóły)"
    static let description = IntentDescription("Podłączone urządzenia USB z nazwą i rodzajem do wyboru z listy.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[USBDeviceEntity]> { .result(value: try await USBDeviceEntity.connected()) }
}

// MARK: - Aplikacje (wybór z listy)

@available(macOS 14.0, *)
struct ApplicationEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Aplikacja")
    static let defaultQuery = ApplicationQuery()
    var id: String
    @Property(title: "Nazwa") var name: String
    @Property(title: "Identyfikator") var bundleID: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name)) }

    init(id: String, name: String) { self.id = id; self.name = name; self.bundleID = id }
}

@available(macOS 14.0, *)
struct ApplicationQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ApplicationEntity] { try await suggestedEntities().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [ApplicationEntity] { await Intents.choices(.application).map { ApplicationEntity(id: $0.id, name: $0.name) } }
}

@available(macOS 14.0, *)
struct IsAppRunningIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy wybrana aplikacja działa"
    static let description = IntentDescription("Zwraca Tak, gdy wskazana aplikacja (wybrana z listy) jest uruchomiona.", categoryName: "autoMate")
    @Parameter(title: "Aplikacja") var app: ApplicationEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy \(\.$app) działa") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let s = try await Intents.snapshot(["app.running_all", "app.running"])
        return .result(value: s.set("app.running_all").contains(app.id) || s.set("app.running").contains(app.id))
    }
}

@available(macOS 14.0, *)
struct IsAppFrontmostIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy wybrana aplikacja jest na wierzchu"
    static let description = IntentDescription("Zwraca Tak, gdy wskazana aplikacja jest na wierzchu.", categoryName: "autoMate")
    @Parameter(title: "Aplikacja") var app: ApplicationEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy \(\.$app) jest na wierzchu") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await Intents.snapshot(["app.frontmost.bundle_id"]).string("app.frontmost.bundle_id") == app.id)
    }
}

// MARK: - Wi-Fi i wyjście audio (wybór z listy)

@available(macOS 14.0, *)
struct WiFiNetworkEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Sieć Wi-Fi")
    static let defaultQuery = WiFiNetworkQuery()
    var id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: id)) }
    init(id: String) { self.id = id }
}

@available(macOS 14.0, *)
struct WiFiNetworkQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WiFiNetworkEntity] { identifiers.map(WiFiNetworkEntity.init) }
    func suggestedEntities() async throws -> [WiFiNetworkEntity] { await Intents.choices(.wifi).map { WiFiNetworkEntity(id: $0.id) } }
}

@available(macOS 14.0, *)
struct IsConnectedToWiFiIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy jestem w wybranej sieci Wi-Fi"
    static let description = IntentDescription("Zwraca Tak, gdy Mac jest w sieci wybranej z listy znanych sieci. Wymaga zgody na lokalizację.", categoryName: "autoMate")
    @Parameter(title: "Sieć") var network: WiFiNetworkEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy jestem w sieci \(\.$network)") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await Intents.snapshot(["wifi.ssid"]).string("wifi.ssid") == network.id)
    }
}

@available(macOS 14.0, *)
struct AudioOutputEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Wyjście audio")
    static let defaultQuery = AudioOutputQuery()
    var id: String
    @Property(title: "Nazwa") var name: String
    @Property(title: "Rodzaj") var kind: AudioOutputKindOption
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name)) }

    init(id: String, name: String, kind: AudioOutputKindOption) { self.id = id; self.name = name; self.kind = kind }

    static func current() async throws -> AudioOutputEntity {
        guard let raw = try await Intents.snapshot(["audio.output"]).string("audio.output") else { throw AutoMateIntentError.missing("audio.output") }
        let parts = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        return AudioOutputEntity(id: parts[0], name: parts.count > 1 ? parts[1] : parts[0], kind: parts.count > 2 ? AudioOutputKindOption(rawValue: parts[2]) ?? .other : .other)
    }
}

@available(macOS 14.0, *)
struct AudioOutputQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AudioOutputEntity] { try await suggestedEntities().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [AudioOutputEntity] { await Intents.choices(.audioOutput).map { AudioOutputEntity(id: $0.id, name: $0.name, kind: .other) } }
}

@available(macOS 14.0, *)
struct GetAudioOutputDetailsIntent: AppIntent {
    static let title: LocalizedStringResource = "Bieżące wyjście audio (szczegóły)"
    static let description = IntentDescription("Wyjście dźwięku z nazwą i rodzajem (słuchawki, Bluetooth, AirPlay, USB, wbudowane).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<AudioOutputEntity> { .result(value: try await AudioOutputEntity.current()) }
}

@available(macOS 14.0, *)
struct IsAudioOutputIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy dźwięk idzie na wybrane wyjście"
    static let description = IntentDescription("Zwraca Tak, gdy bieżącym wyjściem jest urządzenie wybrane z listy.", categoryName: "autoMate")
    @Parameter(title: "Wyjście") var output: AudioOutputEntity
    static var parameterSummary: some ParameterSummary { Summary("Czy dźwięk idzie na \(\.$output)") }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await AudioOutputEntity.current().id == output.id) }
}

// MARK: - Klucz stanu z listy (zamiast wpisywania tekstu)

@available(macOS 14.0, *)
struct StateKeyEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Klucz stanu autoMate")
    static let defaultQuery = StateKeyQuery()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: title), subtitle: LocalizedStringResource(stringLiteral: id)) }

    /// Znane klucze z opisem; źródło prawdy to źródła stanu (te same, których używają reguły).
    static let catalog: [(String, String)] = [
        ("vpn.connected", L("VPN połączony")), ("vpn.active", L("Połączone VPN (nazwy)")), ("vpn.connecting", L("VPN w trakcie łączenia")), ("vpn.full_tunnel", L("VPN przekierowuje cały ruch")),
        ("power.source", L("Źródło zasilania")), ("power.on_battery", L("Na baterii")), ("power.charging", L("Ładowanie")), ("power.battery_level", L("Poziom baterii")),
        ("power.low_power_mode", L("Tryb niskiego zużycia")), ("screen.locked", L("Ekran zablokowany")), ("appearance.mode", L("Wygląd (light/dark)")), ("lid.closed", L("Klapa zamknięta")),
        ("monitor.connected", L("Podłączone monitory")), ("wifi.ssid", L("Nazwa sieci Wi-Fi")), ("lan.connected", L("LAN podłączony")), ("focus.active", L("Skupienie włączone")),
        ("usb.devices", L("Urządzenia USB")), ("volume.mounted", L("Zamontowane dyski")), ("camera.running", L("Kamera w użyciu")), ("audio.playing", L("Gra dźwięk")),
        ("audio.recording", L("Nagrywanie dźwięku")), ("audio.output", L("Wyjście audio")), ("music.track", L("Utwór, który gra")), ("net.internet", L("Internet dostępny")),
        ("net.wifi", L("Wi-Fi aktywne")), ("net.ethernet", L("Ethernet aktywny")), ("net.cellular", L("Sieć komórkowa aktywna")), ("system.thermal", L("Obciążenie termiczne (0–3)")),
        ("system.memory_pressure", L("Presja pamięci (0–2)")), ("resource.memory_free_percent", L("Wolna pamięć (%)")), ("resource.disk_free_gb", L("Wolne miejsce na dysku (GB)")),
        ("bluetooth.connected", L("Połączone urządzenia Bluetooth (nazwy)")), ("bluetooth.count", L("Liczba połączonych urządzeń Bluetooth")), ("app.frontmost.name", L("Aplikacja na wierzchu")),
        ("app.running", L("Uruchomione aplikacje (bundle id)")), ("window.title", L("Tytuł okna na wierzchu")), ("engf.active", L("eNGF: ochrona działa")), ("engf.lockdown", L("eNGF: blokada ruchu")), ("engf.mode", L("eNGF: tryb")),
        ("engf.profile", L("eNGF: profil")), ("engf.findings", L("eNGF: liczba ustaleń")),
        ("intermezzo.timer", L("Intermezzo: stan timera")), ("intermezzo.meeting", L("Intermezzo: spotkanie")), ("intermezzo.work_zone", L("Intermezzo: strefa pracy")),
        ("intermezzo.focus", L("Intermezzo: skupienie")), ("intermezzo.away", L("Intermezzo: poza komputerem")), ("intermezzo.keep_awake", L("Intermezzo: czuwanie")),
    ]
}

@available(macOS 14.0, *)
struct StateKeyQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [StateKeyEntity] { try await suggestedEntities().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [StateKeyEntity] { StateKeyEntity.catalog.map { StateKeyEntity(id: $0.0, title: $0.1) } }
}
