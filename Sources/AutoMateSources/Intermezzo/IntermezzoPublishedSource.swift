import AppKit
import AutoMateCore
import Foundation

/// Stan Intermezzo opublikowany przez nie samo (Intermezzo ≥ 1.43: „Automation: state and events”): plik
/// `~/Library/Application Support/Intermezzo/state.json` oraz powiadomienia `com.automit.Intermezzo.state` i `.event`
/// (`DistributedNotificationCenter`, `userInfo` ma `event` i `json`). Dane zostają na tym Macu i nie zawierają tytułów wydarzeń
/// ani nazw sieci. Zastępuje odczyt z zewnątrz co 2 s: żadnego odpytywania.
public struct IntermezzoPublishedState: Equatable, Sendable {
    public var timer = ""
    public var away = false
    public var focusActive = false
    public var focusModes: Set<String> = []
    public var inMeeting = false
    public var inWorkZone = false
    public var keepAwake = false
    public var lightOn = false
    public var lightKelvin = 0
    public var nextBreakKind = ""
    public var pauseReasons: Set<String> = []
    public var screenLocked = false
    public var vpnConnected = false
    public var watchingVideo = false
    /// Dokumentacja Intermezzo (docs/AUTOMATION.md): kiedy zaczyna się następna przerwa (gdy timer liczy), rodzaj trwającej przerwy i jej koniec.
    public var nextBreakAt: Date?
    public var breakKind: String?
    public var breakEndsAt: Date?
    /// `nil`, gdy godziny pracy nie są egzekwowane (pole `null` w pliku).
    public var inWorkingHours: Bool?
    public var workZoneSources: Set<String> = []

    public init() {}

    /// `nil`, gdy to nie jest poprawny JSON obiektu (np. plik odczytany w połowie zapisu). Brakujące pola zostają domyślne.
    public init?(json: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        timer = root["timer"] as? String ?? ""
        away = root["away"] as? Bool ?? false
        focusActive = root["focusActive"] as? Bool ?? false
        focusModes = Set((root["focusModes"] as? [String]) ?? [])
        inMeeting = root["inMeeting"] as? Bool ?? false
        inWorkZone = root["inWorkZone"] as? Bool ?? false
        keepAwake = root["keepAwake"] as? Bool ?? false
        lightOn = root["lightOn"] as? Bool ?? false
        lightKelvin = (root["lightKelvin"] as? NSNumber)?.intValue ?? 0
        nextBreakKind = root["nextBreakKind"] as? String ?? ""
        pauseReasons = Set((root["pauseReasons"] as? [String]) ?? [])
        screenLocked = root["screenLocked"] as? Bool ?? false
        vpnConnected = root["vpnConnected"] as? Bool ?? false
        watchingVideo = root["watchingVideo"] as? Bool ?? false
        let iso = ISO8601DateFormatter()
        nextBreakAt = (root["nextBreakAt"] as? String).flatMap(iso.date(from:))
        breakKind = root["breakKind"] as? String
        breakEndsAt = (root["breakEndsAt"] as? String).flatMap(iso.date(from:))
        inWorkingHours = root["inWorkingHours"] as? Bool
        workZoneSources = Set((root["workZoneSources"] as? [String]) ?? [])
    }

    /// Przerwa trwa, gdy stan zegara ją nazywa (wartości inne niż „running”/„paused” itp. nie liczą się jako przerwa).
    /// Timer ma wartości `running | paused | onBreak` (dokumentacja Intermezzo).
    public var onBreak: Bool { timer == "onBreak" }
}

public enum IntermezzoKeys {
    public static let running: StateKey = "intermezzo.running"
    public static let timer: StateKey = "intermezzo.timer"
    public static let away: StateKey = "intermezzo.away"
    public static let focus: StateKey = "intermezzo.focus"
    public static let focusModes: StateKey = "intermezzo.focus_modes"
    public static let meeting: StateKey = "intermezzo.meeting"
    public static let workZone: StateKey = "intermezzo.work_zone"
    public static let keepAwake: StateKey = "intermezzo.keep_awake"
    public static let lightOn: StateKey = "intermezzo.light_on"
    public static let lightKelvin: StateKey = "intermezzo.light_kelvin"
    public static let nextBreak: StateKey = "intermezzo.next_break"
    public static let pauseReasons: StateKey = "intermezzo.pause_reasons"
    public static let screenLocked: StateKey = "intermezzo.screen_locked"
    public static let vpn: StateKey = "intermezzo.vpn"
    public static let watchingVideo: StateKey = "intermezzo.watching_video"
    public static let breakKind: StateKey = "intermezzo.break_kind"
    public static let nextBreakAt: StateKey = "intermezzo.next_break_at"
    public static let breakEndsAt: StateKey = "intermezzo.break_ends_at"
    public static let inWorkingHours: StateKey = "intermezzo.in_working_hours"
    public static let workZoneSources: StateKey = "intermezzo.work_zone_sources"
    /// Liczniki zdarzeń chwilowych (przerwa ukończona, pominięta, odłożona): trigger odpala na wzroście.
    public static let breaksCompleted: StateKey = "intermezzo.breaks_completed"
    public static let breaksSkipped: StateKey = "intermezzo.breaks_skipped"
    public static let breaksPostponed: StateKey = "intermezzo.breaks_postponed"

    /// Wszystkie klucze Intermezzo (z opublikowanego stanu i starego odczytu), np. do walidacji `config.yaml`.
    public static let all: Set<StateKey> = [
        running, timer, away, focus, focusModes, meeting, workZone, keepAwake, lightOn, lightKelvin, nextBreak, pauseReasons,
        screenLocked, vpn, watchingVideo, breakKind, nextBreakAt, breakEndsAt, inWorkingHours, workZoneSources,
        breaksCompleted, breaksSkipped, breaksPostponed, IntermezzoSource.breakKey, IntermezzoSource.awakeKey,
    ]

    static func counter(forEvent event: String) -> StateKey? {
        switch event {
        case "breakCompleted": breaksCompleted
        case "breakSkipped": breaksSkipped
        case "breakPostponed": breaksPostponed
        default: nil
        }
    }
}

/// Granica z systemem: plik, powiadomienia i informacja, czy Intermezzo działa. W testach atrapa.
public protocol IntermezzoPublishing: Sendable {
    /// Zawartość `state.json` albo `nil`, gdy pliku nie ma (Intermezzo bez publikowania stanu).
    func readState() -> Data?
    var isRunning: Bool { get }
    /// Rozpoczyna nasłuch; zwrócone domknięcie go kończy. `onState` dostaje JSON z powiadomienia (może być `nil`: wtedy czytaj plik),
    /// `onEvent` nazwę zdarzenia, `onRunningChanged` zmianę „działa / nie działa”.
    func observe(
        onState: @escaping @Sendable (Data?) -> Void, onEvent: @escaping @Sendable (String) -> Void,
        onRunningChanged: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void
}

/// Źródło oparte na opublikowanym stanie. Klucze: `intermezzo.*` (komplet zawsze; bez Intermezzo wszystko fałsz/puste) oraz stare
/// `intermezzo.break` i `intermezzo.awake` dla istniejących wyzwalaczy.
public final class IntermezzoPublishedSource: EventSource, @unchecked Sendable {
    public let id = "intermezzo"
    public let provides: Set<StateKey> = ["intermezzo.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let publisher: any IntermezzoPublishing
    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var state = IntermezzoPublishedState()
    private var running = false
    private var counters: [StateKey: Int] = [:]
    /// Czuwanie włączone przez użytkownika: w czasie przerwy zostaje przy wartości sprzed niej (jak w `IntermezzoSource.tick`).
    private var userAwake = false
    private var stopObserving: (@Sendable () -> Void)?

    public init(publisher: any IntermezzoPublishing) { self.publisher = publisher }

    public static func values(
        _ state: IntermezzoPublishedState, running: Bool, counters: [StateKey: Int], userAwake: Bool? = nil
    ) -> [StateKey: StateValue] {
        // Bez działającego Intermezzo plik jest nieaktualny: wszystko „wyłączone”.
        let s = running ? state : IntermezzoPublishedState()
        var out: [StateKey: StateValue] = [
            IntermezzoKeys.running: .bool(running),
            IntermezzoKeys.timer: .string(s.timer), IntermezzoKeys.away: .bool(s.away), IntermezzoKeys.focus: .bool(s.focusActive),
            IntermezzoKeys.focusModes: .set(s.focusModes), IntermezzoKeys.meeting: .bool(s.inMeeting),
            IntermezzoKeys.workZone: .bool(s.inWorkZone), IntermezzoKeys.keepAwake: .bool(s.keepAwake),
            IntermezzoKeys.lightOn: .bool(s.lightOn), IntermezzoKeys.lightKelvin: .int(s.lightKelvin),
            IntermezzoKeys.nextBreak: .string(s.nextBreakKind), IntermezzoKeys.pauseReasons: .set(s.pauseReasons),
            IntermezzoKeys.screenLocked: .bool(s.screenLocked), IntermezzoKeys.vpn: .bool(s.vpnConnected),
            IntermezzoKeys.watchingVideo: .bool(s.watchingVideo),
            IntermezzoSource.breakKey: .bool(s.onBreak), IntermezzoSource.awakeKey: .bool(running && (userAwake ?? s.keepAwake)),
            IntermezzoKeys.breakKind: .string(s.breakKind ?? ""), IntermezzoKeys.workZoneSources: .set(s.workZoneSources),
        ]
        // Pola opcjonalne: klucz istnieje tylko, gdy Intermezzo podaje wartość (inaczej reguła widziałaby „zawsze fałsz”).
        if let next = s.nextBreakAt { out[IntermezzoKeys.nextBreakAt] = .date(next) }
        if let end = s.breakEndsAt { out[IntermezzoKeys.breakEndsAt] = .date(end) }
        if let hours = s.inWorkingHours { out[IntermezzoKeys.inWorkingHours] = .bool(hours) }
        for key in [IntermezzoKeys.breaksCompleted, IntermezzoKeys.breaksSkipped, IntermezzoKeys.breaksPostponed] {
            out[key] = .int(counters[key] ?? 0)
        }
        return out
    }

    private var snapshotLocked: [StateKey: StateValue] { Self.values(state, running: running, counters: counters, userAwake: userAwake) }

    /// Przerwa podtrzymuje wybudzenie Maca, ale nie jest „włączeniem czuwania”: w jej trakcie wartość się nie zmienia.
    private func updateUserAwake() {
        if !running { userAwake = false } else if !state.onBreak { userAwake = state.keepAwake }
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        guard let data = publisher.readState(), let first = IntermezzoPublishedState(json: data) else {
            throw SourceError.unavailable(L("Intermezzo nie publikuje stanu (włącz „Automation: state and events” w jego ustawieniach)"))
        }
        let isRunning = publisher.isRunning
        // Stan i `emit` przed obserwatorami: powiadomienie, które przyjdzie w trakcie ich instalowania, trafia już na właściwy stan
        // (wcześniej było gubione, a potem nadpisywane starszym odczytem pliku).
        lock.withLock {
            self.emit = emit
            state = first
            running = isRunning
            userAwake = isRunning && first.keepAwake && !first.onBreak
        }
        let stop = publisher.observe(
            onState: { [weak self] json in self?.stateChanged(json) },
            onEvent: { [weak self] event in self?.event(event) },
            onRunningChanged: { [weak self] in self?.runningChanged() })
        let stoppedMeanwhile = lock.withLock { () -> Bool in
            guard self.emit != nil else { return true }
            stopObserving = stop
            return false
        }
        if stoppedMeanwhile { stop() }
    }

    public func stop() async {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            let s = stopObserving
            stopObserving = nil
            emit = nil
            return s
        }
        stop?()
    }

    public func snapshot() async -> [StateKey: StateValue] { lock.withLock { snapshotLocked } }

    private func publish(_ change: () -> Void) {
        lock.withLock {
            guard let emit else { return }
            change()
            updateUserAwake()
            let values = snapshotLocked
            let optional: Set<StateKey> = [IntermezzoKeys.nextBreakAt, IntermezzoKeys.breakEndsAt, IntermezzoKeys.inWorkingHours]
            emit(StateUpdate(set: values, removing: optional.filter { values[$0] == nil }))
        }
    }

    private func stateChanged(_ json: Data?) {
        guard let data = json ?? publisher.readState(), let parsed = IntermezzoPublishedState(json: data) else { return }   // pół-zapis: zostaje stary stan
        let isRunning = publisher.isRunning
        publish { state = parsed; running = isRunning }
    }

    private func event(_ name: String) {
        guard let key = IntermezzoKeys.counter(forEvent: name) else { return }
        publish { counters[key, default: 0] += 1 }
    }

    private func runningChanged() {
        let isRunning = publisher.isRunning
        if isRunning, let data = publisher.readState(), let parsed = IntermezzoPublishedState(json: data) {
            publish { state = parsed; running = true }
        } else {
            publish { running = isRunning }
        }
    }
}

/// Wybiera źródło przy starcie: opublikowany stan, gdy Intermezzo go publikuje (plik istnieje), inaczej dotychczasowy odczyt z zewnątrz.
public final class IntermezzoAdaptiveSource: EventSource, @unchecked Sendable {
    public let id = "intermezzo"
    public let provides: Set<StateKey> = ["intermezzo.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let published: IntermezzoPublishedSource
    private let legacy: IntermezzoSource
    private let publisher: any IntermezzoPublishing
    private let lock = NSLock()
    private var active: (any EventSource)?

    public init(publisher: any IntermezzoPublishing, legacy: IntermezzoSource) {
        self.publisher = publisher
        self.legacy = legacy
        published = IntermezzoPublishedSource(publisher: publisher)
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let chosen: any EventSource = publisher.readState() != nil ? published : legacy
        lock.withLock { active = chosen }
        try await chosen.start(emit: emit)
    }

    public func stop() async {
        let chosen = lock.withLock { () -> (any EventSource)? in let a = active; active = nil; return a }
        await chosen?.stop()
    }

    public func snapshot() async -> [StateKey: StateValue] {
        let chosen = lock.withLock { active }
        return await chosen?.snapshot() ?? [:]
    }
}

/// Prawdziwy system: plik w `~/Library/Application Support/Intermezzo/`, `DistributedNotificationCenter` i `NSWorkspace`.
public struct SystemIntermezzoPublisher: IntermezzoPublishing {
    public static let stateNotification = Notification.Name("com.automit.Intermezzo.state")
    public static let eventNotification = Notification.Name("com.automit.Intermezzo.event")
    private let url: URL

    public init(url: URL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Intermezzo/state.json")) { self.url = url }

    public func readState() -> Data? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= 64 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }

    public var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: IntermezzoCommand.bundleIdentifier).contains { !$0.isTerminated }
    }

    public func observe(
        onState: @escaping @Sendable (Data?) -> Void, onEvent: @escaping @Sendable (String) -> Void,
        onRunningChanged: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let center = DistributedNotificationCenter.default()
        let bundle = IntermezzoCommand.bundleIdentifier
        // Intermezzo to aplikacja paska menu (bez Docka): `didLaunch/didTerminateApplicationNotification` jej nie obejmują, więc
        // uruchomienie i zamknięcie wykrywa KVO listy działających aplikacji; bramka przepuszcza tylko faktyczną zmianę.
        let gate = RunningGate(initial: isRunning)
        let applications = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { workspace, _ in
            let running = workspace.runningApplications.contains { $0.bundleIdentifier == bundle && !$0.isTerminated }
            if gate.update(running) { onRunningChanged() }
        }
        let tokens: [(NotificationCenter, NSObjectProtocol)] = [
            (center, center.addImmediateObserver(forName: Self.stateNotification) { note in
                onState((note.userInfo?["json"] as? String).map { Data($0.utf8) })
            }),
            (center, center.addImmediateObserver(forName: Self.eventNotification) { note in
                if let event = note.userInfo?["event"] as? String { onEvent(event) }
            }),
        ]
        nonisolated(unsafe) let owned = tokens
        nonisolated(unsafe) let observation = applications
        return { for (c, token) in owned { c.removeObserver(token) }; observation.invalidate() }
    }
}

/// Przepuszcza tylko zmianę „działa / nie działa” (KVO listy aplikacji odzywa się przy każdej aplikacji w systemie).
final class RunningGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Bool

    init(initial: Bool) { last = initial }

    /// `true`, gdy wartość różni się od poprzedniej.
    func update(_ value: Bool) -> Bool {
        lock.withLock {
            defer { last = value }
            return last != value
        }
    }
}
