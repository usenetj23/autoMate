import Foundation
import AutoMateCore

/// Klucze prostych źródeł systemowych. Zdarzenia chwilowe są licznikami: odpala ich wzrost.
public enum SystemStateKeys {
    public static let screenLocked: StateKey = "screen.locked"
    public static let appearanceMode: StateKey = "appearance.mode"
    public static let lidClosed: StateKey = "lid.closed"
    public static let monitors: StateKey = "monitor.connected"
    public static let musicTrack: StateKey = "music.track"
    public static let awayCount: StateKey = "activity.away_count"
    public static let returnCount: StateKey = "activity.return_count"
    public static let spaceCount: StateKey = "activity.space_count"
    public static let screensSleepCount: StateKey = "activity.screens_sleep_count"
    public static let screensWakeCount: StateKey = "activity.screens_wake_count"
    public static let netInternet: StateKey = "net.internet"
    public static let netWiFi: StateKey = "net.wifi"
    public static let netEthernet: StateKey = "net.ethernet"
    public static let netCellular: StateKey = "net.cellular"
    public static let netLoopback: StateKey = "net.loopback"
    public static let thermalLevel: StateKey = "system.thermal"
    public static let memoryPressure: StateKey = "system.memory_pressure"
    public static let audioOutput: StateKey = "audio.output"
    public static let wifiSSID: StateKey = "wifi.ssid"
    public static let lanConnected: StateKey = "lan.connected"
    public static let focusActive: StateKey = "focus.active"
    public static let usbDevices: StateKey = "usb.devices"
    public static let volumes: StateKey = "volume.mounted"
    public static let camerasRunning: StateKey = "camera.running"
    public static let audioPlaying: StateKey = "audio.playing"
    public static let audioRecording: StateKey = "audio.recording"
    public static let sleepCount: StateKey = "sleep.sleep_count"
    public static let wakeCount: StateKey = "sleep.wake_count"
    public static let loginCount: StateKey = "session.login_count"
    public static let logoutCount: StateKey = "session.logout_count"

    public static let all: Set<StateKey> = [
        screenLocked, appearanceMode, lidClosed, monitors, sleepCount, wakeCount, loginCount, logoutCount,
        wifiSSID, lanConnected, focusActive, usbDevices, volumes, camerasRunning, audioPlaying, audioRecording,
        musicTrack, awayCount, returnCount, spaceCount, screensSleepCount, screensWakeCount,
        netInternet, netWiFi, netEthernet, netCellular, netLoopback, thermalLevel, memoryPressure, audioOutput,
    ]
}

/// Granica z systemem dla prostego źródła: bieżący stan i powiadomienie, że mógł się zmienić.
public protocol SystemStateProviding: Sendable {
    /// Komplet kluczy źródła. Może być wołane z dowolnego wątku.
    func state() -> [StateKey: StateValue]
    /// Rzuca `SourceError`, gdy nasłuchu nie da się założyć. `onChange` nigdy synchronicznie z `state()`.
    func start(onChange: @escaping @Sendable () -> Void) throws
    /// Idempotentne.
    func stop()
    /// Rejestr podaje, jak poprosić o ponowienie startu (dostawca woła to, gdy minęła przyczyna odmowy lub czekania).
    func setRetryHandler(_ handler: @escaping @Sendable () -> Void)
}

extension SystemStateProviding {
    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) {}
}

/// Źródło jednego rodzaju stanu systemu. Id to pierwszy człon kluczy (`lid` → `lid.closed`).
public final class SystemStateSource: EventSource {
    public let id: String
    public let provides: Set<StateKey>
    public let requires: Set<Permission> = []
    public let debounce: Duration

    private let keys: Set<StateKey>
    private let provider: any SystemStateProviding

    public init(id: String, keys: Set<StateKey>, debounce: Duration, provider: any SystemStateProviding) {
        self.id = id
        self.keys = keys
        self.provides = [StateKey("\(id).*")]
        self.debounce = debounce
        self.provider = provider
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let provider = self.provider
        let keys = self.keys
        try provider.start {
            let state = provider.state()
            emit(StateUpdate(set: state, removing: keys.subtracting(state.keys)))
        }
    }

    public func stop() async { provider.stop() }

    public func snapshot() async -> [StateKey: StateValue] { provider.state() }

    public func setRetryHandler(_ handler: @escaping @Sendable () -> Void) { provider.setRetryHandler(handler) }
}

/// Logowanie to moment sprzed startu demona, a restart demona nie może go udawać.
public enum SessionLogin {
    /// LaunchAgent startuje przy logowaniu; późniejszy start aplikacji nie jest już „logowaniem”.
    static let freshness: TimeInterval = 300

    public static func shouldFire(login: Date?, handled: Date?, now: Date) -> Bool {
        guard let login, login != handled else { return false }
        if let handled, handled > login { return false }
        return now.timeIntervalSince(login) <= freshness
    }
}

/// Element `monitor.connected`: `uuid\tnazwa`, jak w kluczu `events` kalendarza.
public enum MonitorElement {
    public static func encode(uuid: String, name: String) -> String {
        "\(uuid)\t\(name.replacingOccurrences(of: "\t", with: " "))"
    }

    /// `id\tnazwa\tkategoria` (USB): kategoria to trzeci człon, który detektor zdejmuje z nazwy.
    public static func encode(uuid: String, name: String, category: String) -> String {
        encode(uuid: uuid, name: name) + "\t" + category
    }
}
