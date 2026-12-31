import AppIntents
import AutoMateApp
import AutoMateCore
import Foundation

// Akcje autoMate w aplikacji Skróty (jak „Trypa”): odczyty stanu systemu użyteczne jako warunki („Jeśli”) oraz sterowanie regułami plikowymi.
// Intencje działają w procesie działającej aplikacji, więc czytają jej stan przez `IntentBridge`. Źródło, które nie działało, startuje na czas
// odczytu (dzierżawa), a po odczycie jest zwalniane: żadnego stałego kosztu baterii.

struct AutoMateIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
    static let unavailable = AutoMateIntentError(message: L("autoMate nie jest gotowy (wstrzymany albo jeszcze startuje)."))
    static func missing(_ what: String) -> AutoMateIntentError {
        AutoMateIntentError(message: L("Brak danych: \(what) (źródło niedostępne albo brak zgody w Ustawieniach → Uprawnienia)."))
    }
}

enum Intents {
    static func read(_ key: String) async throws -> StateValue {
        guard let query = IntentBridge.shared.query else { throw AutoMateIntentError.unavailable }
        guard let value = await query([key])[key] else { throw AutoMateIntentError.missing(key) }
        return value
    }

    static func bool(_ key: String) async throws -> Bool {
        if case .bool(let b) = try await read(key) { return b }
        throw AutoMateIntentError.missing(key)
    }

    static func int(_ key: String) async throws -> Int {
        switch try await read(key) {
        case .int(let i): return i
        case .double(let d): return Int(d.rounded())
        default: throw AutoMateIntentError.missing(key)
        }
    }

    static func double(_ key: String) async throws -> Double {
        switch try await read(key) {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: throw AutoMateIntentError.missing(key)
        }
    }

    static func text(_ key: String) async throws -> String {
        switch try await read(key) {
        case .string(let s): return s
        case .set(let items): return items.sorted().joined(separator: "\n")
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .date(let d): return ISO8601DateFormatter().string(from: d)
        }
    }

    /// Zbiór jako lista nazw (element `id\tnazwa\t…` → samo `nazwa`, gdy ma więcej członów).
    static func names(_ key: String) async throws -> [String] {
        guard case .set(let items) = try await read(key) else { throw AutoMateIntentError.missing(key) }
        return items.map { item -> String in
            let parts = item.split(separator: "\t", omittingEmptySubsequences: false)
            return parts.count >= 2 ? String(parts[1]) : item
        }.sorted()
    }
}

// MARK: - Warunki (zwracają Tak/Nie)

@available(macOS 14.0, *)
struct GetVPNConnectedIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy VPN jest połączony"
    static let description = IntentDescription("Zwraca Tak, gdy jakikolwiek VPN jest połączony.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("vpn.connected")) }
}

@available(macOS 14.0, *)
struct GetScreenLockedIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy ekran jest zablokowany"
    static let description = IntentDescription("Zwraca Tak, gdy ekran jest zablokowany.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("screen.locked")) }
}

@available(macOS 14.0, *)
struct GetOnBatteryIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy Mac działa na baterii"
    static let description = IntentDescription("Zwraca Tak, gdy Mac jest zasilany z baterii.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("power.on_battery")) }
}

@available(macOS 14.0, *)
struct GetLowPowerModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy włączony jest tryb niskiego zużycia"
    static let description = IntentDescription("Zwraca Tak, gdy działa tryb niskiego zużycia energii.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("power.low_power_mode")) }
}

@available(macOS 14.0, *)
struct GetFocusActiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy włączone jest skupienie"
    static let description = IntentDescription("Zwraca Tak, gdy działa jakikolwiek tryb skupienia (wymaga zgody na status skupienia).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("focus.active")) }
}

@available(macOS 14.0, *)
struct GetInternetReachableIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy internet jest dostępny"
    static let description = IntentDescription("Zwraca Tak, gdy działa jakikolwiek interfejs sieciowy z dostępem do internetu.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("net.internet")) }
}

@available(macOS 14.0, *)
struct GetCameraInUseIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy kamera jest używana"
    static let description = IntentDescription("Zwraca Tak, gdy jakakolwiek aplikacja używa kamery.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("camera.running")) }
}

@available(macOS 14.0, *)
struct GetMicrophoneInUseIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy mikrofon jest używany"
    static let description = IntentDescription("Zwraca Tak, gdy jakakolwiek aplikacja nagrywa z mikrofonu.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("audio.recording")) }
}

@available(macOS 14.0, *)
struct GetAudioPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy gra dźwięk"
    static let description = IntentDescription("Zwraca Tak, gdy system odtwarza dźwięk.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("audio.playing")) }
}

// MARK: - Wartości

@available(macOS 14.0, *)
struct GetBatteryLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Poziom baterii"
    static let description = IntentDescription("Poziom naładowania baterii w procentach (0–100).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: try await Intents.int("power.battery_level")) }
}

@available(macOS 14.0, *)
struct GetPowerSourceIntent: AppIntent {
    static let title: LocalizedStringResource = "Źródło zasilania"
    static let description = IntentDescription("ac, battery albo ups.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text("power.source")) }
}

@available(macOS 14.0, *)
struct GetWiFiNetworkIntent: AppIntent {
    static let title: LocalizedStringResource = "Bieżąca sieć Wi-Fi"
    static let description = IntentDescription("Nazwa sieci Wi-Fi albo pusty tekst. Wymaga zgody na lokalizację.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text("wifi.ssid")) }
}

@available(macOS 14.0, *)
struct GetFreeMemoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Wolna pamięć RAM (%)"
    static let description = IntentDescription("Procent wolnej pamięci.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: try await Intents.int("resource.memory_free_percent")) }
}

@available(macOS 14.0, *)
struct GetFreeDiskIntent: AppIntent {
    static let title: LocalizedStringResource = "Wolne miejsce na dysku (GB)"
    static let description = IntentDescription("Wolne miejsce na dysku startowym w GB.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Double> { .result(value: try await Intents.double("resource.disk_free_gb")) }
}

@available(macOS 14.0, *)
struct GetThermalStateIntent: AppIntent {
    static let title: LocalizedStringResource = "Obciążenie termiczne"
    static let description = IntentDescription("0 = nominalne, 1 = podwyższone, 2 = wysokie, 3 = krytyczne.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: try await Intents.int("system.thermal")) }
}

@available(macOS 14.0, *)
struct GetDisplayCountIntent: AppIntent {
    static let title: LocalizedStringResource = "Liczba monitorów"
    static let description = IntentDescription("Liczba podłączonych monitorów.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: try await Intents.names("monitor.connected").count) }
}

@available(macOS 14.0, *)
struct GetAudioOutputIntent: AppIntent {
    static let title: LocalizedStringResource = "Wyjście audio"
    static let description = IntentDescription("Nazwa bieżącego urządzenia wyjściowego dźwięku.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let value = try await Intents.text("audio.output")
        let parts = value.split(separator: "\t", omittingEmptySubsequences: false)
        return .result(value: parts.count >= 2 ? String(parts[1]) : value)
    }
}

@available(macOS 14.0, *)
struct GetBluetoothDevicesIntent: AppIntent {
    static let title: LocalizedStringResource = "Połączone urządzenia Bluetooth"
    static let description = IntentDescription("Lista nazw połączonych urządzeń Bluetooth.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> { .result(value: try await Intents.names("bluetooth.connected")) }
}

@available(macOS 14.0, *)
struct GetUSBDevicesIntent: AppIntent {
    static let title: LocalizedStringResource = "Podłączone urządzenia USB"
    static let description = IntentDescription("Lista nazw podłączonych urządzeń USB.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> { .result(value: try await Intents.names("usb.devices")) }
}

@available(macOS 14.0, *)
struct GetStateValueIntent: AppIntent {
    static let title: LocalizedStringResource = "Odczytaj wartość stanu autoMate"
    static let description = IntentDescription("Dowolna wartość stanu autoMate wybrana z listy; zbiory jako lista wierszy.", categoryName: "autoMate")
    @Parameter(title: "Wartość") var key: StateKeyEntity
    static var parameterSummary: some ParameterSummary { Summary("Odczytaj \(\.$key)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text(key.id)) }
}

// MARK: - Więcej odczytów

@available(macOS 14.0, *)
struct GetFrontmostAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Aplikacja na wierzchu"
    static let description = IntentDescription("Nazwa aplikacji, która jest na wierzchu.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text("app.frontmost.name")) }
}

@available(macOS 14.0, *)
struct GetChargingIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy bateria się ładuje"
    static let description = IntentDescription("Zwraca Tak, gdy bateria się ładuje.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("power.charging")) }
}

@available(macOS 14.0, *)
struct GetWiFiActiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy Wi-Fi jest aktywne"
    static let description = IntentDescription("Zwraca Tak, gdy interfejs Wi-Fi działa.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("net.wifi")) }
}

@available(macOS 14.0, *)
struct GetEthernetActiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy Ethernet jest aktywny"
    static let description = IntentDescription("Zwraca Tak, gdy interfejs Ethernet działa.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("net.ethernet")) }
}

@available(macOS 14.0, *)
struct GetMemoryPressureIntent: AppIntent {
    static let title: LocalizedStringResource = "Presja pamięci"
    static let description = IntentDescription("0 = normalna, 1 = ostrzeżenie, 2 = krytyczna.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: try await Intents.int("system.memory_pressure")) }
}

@available(macOS 14.0, *)
struct GetMusicTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Utwór, który gra"
    static let description = IntentDescription("Utwór z Apple Music albo Spotify (pusty, gdy nic nie gra).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text("music.track")) }
}

@available(macOS 14.0, *)
struct GetIntermezzoBreakIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy trwa przerwa w Intermezzo"
    static let description = IntentDescription("Zwraca Tak, gdy w Intermezzo trwa przerwa.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("intermezzo.break")) }
}

@available(macOS 14.0, *)
struct GetIntermezzoTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Stan timera Intermezzo"
    static let description = IntentDescription("Stan timera przerw (np. running, paused). Wymaga włączonej w Intermezzo opcji publikowania stanu.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: try await Intents.text("intermezzo.timer")) }
}

@available(macOS 14.0, *)
struct GetIntermezzoMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy trwa spotkanie (Intermezzo)"
    static let description = IntentDescription("Zwraca Tak, gdy Intermezzo wykrywa spotkanie. Wymaga publikowania stanu w Intermezzo.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("intermezzo.meeting")) }
}

@available(macOS 14.0, *)
struct GetIntermezzoWorkZoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy jestem w strefie pracy (Intermezzo)"
    static let description = IntentDescription("Zwraca Tak, gdy Intermezzo uznaje, że jesteś w strefie pracy. Wymaga publikowania stanu w Intermezzo.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("intermezzo.work_zone")) }
}

@available(macOS 14.0, *)
struct GetEngfProtectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy eNGF chroni"
    static let description = IntentDescription("Zwraca Tak, gdy filtr eNGF działa, nie jest wstrzymany i stosuje aktualne reguły. Wymaga włączenia engfctl w eNGF (Ustawienia, Prywatność i dane).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> { .result(value: try await Intents.bool("engf.active")) }
}

@available(macOS 14.0, *)
struct GetUptimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Czas działania systemu (s)"
    static let description = IntentDescription("Sekundy od uruchomienia systemu.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: Int(ProcessInfo.processInfo.systemUptime)) }
}

@available(macOS 14.0, *)
struct GetTotalMemoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Całkowita pamięć RAM (GB)"
    static let description = IntentDescription("Zainstalowana pamięć RAM w GB.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Int> { .result(value: Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())) }
}

// MARK: - Sterowanie autoMate

@available(macOS 14.0, *)
struct PauseAutoMateIntent: AppIntent {
    static let title: LocalizedStringResource = "Wstrzymaj autoMate"
    static let description = IntentDescription("Wstrzymuje monitorowanie, wyzwalacze i reguły plikowe (jak „Wstrzymaj” w menu).", categoryName: "autoMate")
    func perform() async throws -> some IntentResult {
        guard let set = IntentBridge.shared.setPaused else { throw AutoMateIntentError.unavailable }
        await set(true)
        return .result()
    }
}

@available(macOS 14.0, *)
struct ResumeAutoMateIntent: AppIntent {
    static let title: LocalizedStringResource = "Wznów autoMate"
    static let description = IntentDescription("Wznawia monitorowanie, wyzwalacze i reguły plikowe.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult {
        guard let set = IntentBridge.shared.setPaused else { throw AutoMateIntentError.unavailable }
        await set(false)
        return .result()
    }
}

@available(macOS 14.0, *)
struct GetAutoMatePausedIntent: AppIntent {
    static let title: LocalizedStringResource = "Czy autoMate jest wstrzymany"
    static let description = IntentDescription("Zwraca Tak, gdy autoMate jest wstrzymany.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let paused = IntentBridge.shared.isPaused else { throw AutoMateIntentError.unavailable }
        return .result(value: await paused())
    }
}

@available(macOS 14.0, *)
struct TriggerEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Wyzwalacz")
    static let defaultQuery = TriggerQuery()
    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name)) }
}

@available(macOS 14.0, *)
struct TriggerQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [TriggerEntity] {
        try await all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [TriggerEntity] { try await all() }
    private func all() async throws -> [TriggerEntity] {
        guard let list = IntentBridge.shared.triggers else { throw AutoMateIntentError.unavailable }
        return await list().map { TriggerEntity(id: $0.id, name: $0.name) }
    }
}

@available(macOS 14.0, *)
struct GetTriggersIntent: AppIntent {
    static let title: LocalizedStringResource = "Lista wyzwalaczy"
    static let description = IntentDescription("Nazwy wyzwalaczy zapisanych w autoMate.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard let list = IntentBridge.shared.triggers else { throw AutoMateIntentError.unavailable }
        return .result(value: await list().map(\.name))
    }
}

@available(macOS 14.0, *)
struct RunTriggerIntent: AppIntent {
    static let title: LocalizedStringResource = "Uruchom wyzwalacz teraz"
    static let description = IntentDescription("Wykonuje akcję wyzwalacza bez czekania na zdarzenie (jak „Uruchom teraz” w oknie).", categoryName: "autoMate")
    @Parameter(title: "Wyzwalacz") var trigger: TriggerEntity
    static var parameterSummary: some ParameterSummary { Summary("Uruchom \(\.$trigger)") }
    func perform() async throws -> some IntentResult {
        guard let run = IntentBridge.shared.runTrigger else { throw AutoMateIntentError.unavailable }
        guard await run(trigger.id) else { throw AutoMateIntentError(message: L("Nie ma takiego wyzwalacza.")) }
        return .result()
    }
}

// MARK: - Reguły plikowe (z pomysłów Hazela)

@available(macOS 14.0, *)
struct FolderEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Folder reguł plikowych")
    static let defaultQuery = FolderQuery()
    let id: UUID
    let path: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: (path as NSString).abbreviatingWithTildeInPath)) }
}

@available(macOS 14.0, *)
struct FolderQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [FolderEntity] { try await all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [FolderEntity] { try await all() }
    private func all() async throws -> [FolderEntity] {
        guard let files = IntentBridge.shared.files else { throw AutoMateIntentError.unavailable }
        return await files.folders().map { FolderEntity(id: $0.id, path: $0.path) }
    }
}

enum FilesIntents {
    static var service: any FileIntentServing {
        get throws {
            guard let files = IntentBridge.shared.files else { throw AutoMateIntentError.unavailable }
            return files
        }
    }
}

@available(macOS 14.0, *)
struct GetFoldersIntent: AppIntent {
    static let title: LocalizedStringResource = "Foldery reguł plikowych"
    static let description = IntentDescription("Ścieżki folderów obserwowanych przez reguły plikowe.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        .result(value: try await FilesIntents.service.folders().map(\.path))
    }
}

@available(macOS 14.0, *)
struct RunRulesOnFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Uruchom reguły na folderze"
    static let description = IntentDescription("Przetwarza folder jego regułami (jak „Uruchom teraz”). Folder w trybie podglądu jest tylko podglądany.", categoryName: "autoMate")
    @Parameter(title: "Folder") var folder: FolderEntity
    @Parameter(title: "Tylko podgląd", default: false) var previewOnly: Bool
    static var parameterSummary: some ParameterSummary { Summary("Uruchom reguły na \(\.$folder), tylko podgląd: \(\.$previewOnly)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await try FilesIntents.service.run(folderID: folder.id, preview: previewOnly))
    }
}

@available(macOS 14.0, *)
struct ProcessFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Przetwórz pliki regułami"
    static let description = IntentDescription("Uruchamia reguły folderu na wskazanych plikach (bez folderu: folderu, który obejmuje plik). Folder w trybie podglądu jest tylko podglądany.", categoryName: "autoMate")
    @Parameter(title: "Pliki") var files: [IntentFile]
    @Parameter(title: "Folder (opcjonalnie)") var folder: FolderEntity?
    @Parameter(title: "Tylko podgląd", default: false) var previewOnly: Bool
    static var parameterSummary: some ParameterSummary { Summary("Przetwórz \(\.$files) regułami") { \.$folder; \.$previewOnly } }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let paths = files.compactMap { $0.fileURL?.path }
        return .result(value: await try FilesIntents.service.process(paths: paths, folderID: folder?.id, preview: previewOnly))
    }
}

@available(macOS 14.0, *)
struct SetFolderEnabledIntent: AppIntent {
    static let title: LocalizedStringResource = "Włącz lub wyłącz folder reguł"
    static let description = IntentDescription("Włącza albo wyłącza obserwowanie folderu przez reguły plikowe.", categoryName: "autoMate")
    @Parameter(title: "Folder") var folder: FolderEntity
    @Parameter(title: "Włączony", default: true) var enabled: Bool
    static var parameterSummary: some ParameterSummary { Summary("Folder \(\.$folder) włączony: \(\.$enabled)") }
    func perform() async throws -> some IntentResult {
        try await FilesIntents.service.setFolderEnabled(folder.id, enabled)
        return .result()
    }
}

@available(macOS 14.0, *)
struct SetFolderPreviewOnlyIntent: AppIntent {
    static let title: LocalizedStringResource = "Przełącz folder w tryb podglądu"
    static let description = IntentDescription("Wymusza tryb podglądu folderu (nic nie zmienia plików). Wyjście z podglądu możliwe tylko w oknie autoMate.", categoryName: "autoMate")
    @Parameter(title: "Folder") var folder: FolderEntity
    static var parameterSummary: some ParameterSummary { Summary("Podgląd dla \(\.$folder)") }
    func perform() async throws -> some IntentResult {
        try await FilesIntents.service.setFolderPreviewOnly(folder.id)
        return .result()
    }
}

@available(macOS 14.0, *)
struct GetRecentFileActionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Ostatnie akcje reguł plikowych"
    static let description = IntentDescription("Wiersze z dziennika akcji (od najnowszej).", categoryName: "autoMate")
    @Parameter(title: "Ile", default: 10) var limit: Int
    static var parameterSummary: some ParameterSummary { Summary("Ostatnie \(\.$limit) akcji reguł plikowych") }
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        .result(value: await try FilesIntents.service.recentActions(limit: limit))
    }
}

@available(macOS 14.0, *)
struct UndoLastFileBatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Cofnij ostatnie akcje reguł plikowych"
    static let description = IntentDescription("Cofa ostatnią partię akcji (przeniesienia, nazwy, tagi); nic nie nadpisuje i odmawia, gdy plik jest już inny.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: await try FilesIntents.service.undoLastBatch()) }
}

@available(macOS 14.0, *)
struct GetFileRulesStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Stan reguł plikowych"
    static let description = IntentDescription("Krótki opis: liczba folderów, niedostępnych, w trybie podglądu i ewentualny błąd pliku reguł.", categoryName: "autoMate")
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: await try FilesIntents.service.status()) }
}
