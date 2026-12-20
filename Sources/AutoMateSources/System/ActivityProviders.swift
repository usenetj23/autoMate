import AppKit
import Foundation
import Network
import AutoMateCore

// MARK: - Użytkownik i ekrany

/// Liczniki zdarzeń sesji i ekranu: przełączenie użytkownika (odejście i powrót), przełączenie Space, wygaszenie i
/// wybudzenie ekranów. Wszystko z powiadomień `NSWorkspace`, bez zgód i bez odpytywania.
public final class SystemActivityProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [StateKey: Int] = [:]
    private var onChange: (@Sendable () -> Void)?
    private var tokens: [any NSObjectProtocol] = []

    public init() {}

    private static let keys: [(Notification.Name, StateKey)] = [
        (NSWorkspace.sessionDidResignActiveNotification, SystemStateKeys.awayCount),
        (NSWorkspace.sessionDidBecomeActiveNotification, SystemStateKeys.returnCount),
        (NSWorkspace.activeSpaceDidChangeNotification, SystemStateKeys.spaceCount),
        (NSWorkspace.screensDidSleepNotification, SystemStateKeys.screensSleepCount),
        (NSWorkspace.screensDidWakeNotification, SystemStateKeys.screensWakeCount),
    ]

    public func state() -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: Self.keys.map { ($0.1, .int(counts[$0.1] ?? 0)) }) }
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        lock.withLock { self.onChange = onChange }
        let center = NSWorkspace.shared.notificationCenter
        let added = Self.keys.map { name, key in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.counts[key, default: 0] += 1 }
                self.lock.withLock { self.onChange }?()
            }
        }
        lock.withLock { tokens = added }
    }

    public func stop() {
        let old = lock.withLock { defer { tokens = []; onChange = nil }; return tokens }
        for token in old { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}

// MARK: - Łączność

/// Które interfejsy sieciowe są dostępne: internet (ścieżka spełniona), Wi-Fi, Ethernet, komórkowy i pętla zwrotna.
/// Jeden `NWPathMonitor`, zdarzeniowo. „Dostępny” znaczy, że interfejs jest aktywny, a nie że prowadzi tamtędy ruch.
public final class SystemNetworkProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var flags: [StateKey: Bool] = [:]
    private var onChange: (@Sendable () -> Void)?

    public init() {}

    static func flags(for path: NWPath) -> [StateKey: Bool] {
        func has(_ type: NWInterface.InterfaceType) -> Bool { path.availableInterfaces.contains { $0.type == type } }
        return [
            SystemStateKeys.netInternet: path.status == .satisfied,
            SystemStateKeys.netWiFi: has(.wifi),
            SystemStateKeys.netEthernet: has(.wiredEthernet),
            SystemStateKeys.netCellular: has(.cellular),
            SystemStateKeys.netLoopback: has(.loopback),
        ]
    }

    public func state() -> [StateKey: StateValue] {
        lock.withLock { flags.mapValues { .bool($0) } }
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let monitor = NWPathMonitor()
        let first = DispatchSemaphore(value: 0)
        let seen = LockedFlag()
        let gaveUp = LockedFlag()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let new = Self.flags(for: path)
            let changed = self.lock.withLock { () -> Bool in defer { self.flags = new }; return self.flags != new }
            if seen.setOnce() {
                first.signal()
                if gaveUp.isSet { self.lock.withLock { self.onChange }?() }      // spóźniona pierwsza ścieżka to zmiana
            } else if changed {
                self.lock.withLock { self.onChange }?()
            }
        }
        lock.withLock {
            self.monitor = monitor
            self.onChange = onChange
        }
        monitor.start(queue: DispatchQueue(label: "pl.automate.net"))
        SystemLANProvider.awaitFirstPath(first, seen: seen, gaveUp: gaveUp, onChange: onChange)
    }

    public func stop() {
        let old = lock.withLock { () -> NWPathMonitor? in defer { monitor = nil; onChange = nil }; return monitor }
        old?.cancel()
    }
}

// MARK: - Obciążenie systemu

/// `system.thermal` (0 nominalny … 3 krytyczny) i `system.memory_pressure` (0 normalna, 1 ostrzeżenie, 2 krytyczna).
/// Oba zdarzeniowo: powiadomienie o stanie termicznym i źródło presji pamięci z libdispatch.
public final class SystemPressureProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var observer: (any NSObjectProtocol)?
    private var memorySource: DispatchSourceMemoryPressure?

    public init() {}

    static func thermalLevel(_ state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 0
        }
    }

    /// Wartość `kern.memorystatus_vm_pressure_level`: 1 normalna, 2 ostrzeżenie, 4 krytyczna.
    static func memoryLevel(sysctl value: Int32) -> Int { value >= 4 ? 2 : (value >= 2 ? 1 : 0) }

    private static func readMemoryLevel() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 ? memoryLevel(sysctl: value) : 0
    }

    public func state() -> [StateKey: StateValue] {
        [
            SystemStateKeys.thermalLevel: .int(Self.thermalLevel(ProcessInfo.processInfo.thermalState)),
            SystemStateKeys.memoryPressure: .int(Self.readMemoryLevel()),
        ]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let token = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in onChange() }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler { onChange() }
        source.resume()
        lock.withLock {
            observer = token
            memorySource = source
        }
    }

    public func stop() {
        let (token, source) = lock.withLock { () -> ((any NSObjectProtocol)?, DispatchSourceMemoryPressure?) in
            defer { observer = nil; memorySource = nil }
            return (observer, memorySource)
        }
        if let token { NotificationCenter.default.removeObserver(token) }
        source?.cancel()
    }
}

// MARK: - Muzyka

/// Bieżący utwór: Apple Music i Spotify rozgłaszają zmiany powiadomieniami rozproszonymi z metadanymi (bez zgód).
public struct MusicTrack: Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var genre: String

    public init(title: String, artist: String, album: String, genre: String) {
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
    }

    /// Wartość klucza `music.track`: pola rozdzielone tabulatorem (tabulator w polu zamieniany na spację).
    public var encoded: String {
        [title, artist, album, genre].map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t")
    }

    public static func decode(_ value: String) -> MusicTrack? {
        let parts = value.components(separatedBy: "\t")
        guard parts.count == 4, !value.isEmpty else { return nil }
        return MusicTrack(title: parts[0], artist: parts[1], album: parts[2], genre: parts[3])
    }

    /// Z `userInfo` powiadomienia odtwarzacza: utwór, gdy odtwarzanie trwa; `nil` przy pauzie, stopie i braku danych.
    public static func playing(from userInfo: [AnyHashable: Any]?) -> MusicTrack? {
        guard let info = userInfo, (info["Player State"] as? String)?.lowercased() == "playing",
              let title = info["Name"] as? String, !title.isEmpty else { return nil }
        return MusicTrack(
            title: title, artist: info["Artist"] as? String ?? "", album: info["Album"] as? String ?? "",
            genre: info["Genre"] as? String ?? "")
    }
}

/// Stan wielu odtwarzaczy naraz: pauza w jednym (np. Spotify) nie może skasować utworu, który gra w drugim (Apple Music).
/// Wynik to utwór ostatnio uruchomionego odtwarzacza, który nadal gra; gdy ten przestał, dowolny inny grający; inaczej pusty tekst.
struct MusicPlayers {
    private var tracks: [String: MusicTrack] = [:]
    private var lastActive: String?

    /// Zwraca kodowany utwór po uwzględnieniu powiadomienia odtwarzacza `player` (`nil` = pauza, stop albo brak danych).
    mutating func update(player: String, track: MusicTrack?) -> String {
        tracks[player] = track
        if track != nil { lastActive = player }
        let chosen = lastActive.flatMap { tracks[$0] }
            ?? tracks.sorted { $0.key < $1.key }.first?.value
        return chosen?.encoded ?? ""
    }
}

/// `music.track`: kodowany utwór, który teraz gra, albo pusty tekst.
public final class SystemMusicProvider: SystemStateProviding, @unchecked Sendable {
    private static let names = ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo", "com.spotify.client.PlaybackStateChanged"]

    private let lock = NSLock()
    private var current = ""
    private var players = MusicPlayers()
    private var tokens: [any NSObjectProtocol] = []

    public init() {}

    public func state() -> [StateKey: StateValue] { [SystemStateKeys.musicTrack: .string(lock.withLock { current })] }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let center = DistributedNotificationCenter.default()
        let added = Self.names.map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] note in
                guard let self else { return }
                let track = MusicTrack.playing(from: note.userInfo)
                self.lock.withLock { self.current = self.players.update(player: note.name.rawValue, track: track) }
                onChange()
            }
        }
        lock.withLock { tokens = added }
    }

    public func stop() {
        let old = lock.withLock { defer { tokens = []; current = ""; players = MusicPlayers() }; return tokens }
        for token in old { DistributedNotificationCenter.default().removeObserver(token) }
    }
}
