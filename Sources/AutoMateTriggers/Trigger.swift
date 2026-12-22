import Foundation
import AutoMateSources

/// Zdarzenie wyzwalacza; surowa wartość to słowo wejścia skrótu (i wartość w `triggers.yaml`).
public enum TriggerEvent: String, CaseIterable, Codable, Sendable, Hashable {
    case connected, disconnected, started, ended, launched, quit
    case activated, deactivated, acAdapterConnected, acAdapterDisconnected
    case batteryAbove, batteryBelow, matched, unmatched
    case sleep, wake, locked, unlocked, login, logout, open, closed, light, dark
    case minute, hour, day, week
    case sunrise, sunset, focusOn, focusOff, on, off, added, modified, removed
    case startPlaying, stopPlaying, startRecording, stopRecording, pressed
    case trackStarted, trackStopped, userAway, userReturn, spaceChanged, screensSleep, screensWake
    case clicked, idle, returned, thresholdReached, thresholdCleared
    case arrived, left, inRange, outOfRange
    case breakBegan, breakFinished, awakeOn, awakeOff
    /// Zdarzenia z opublikowanego stanu Intermezzo (≥ 1.43).
    case breakCompleted, breakSkipped, breakPostponed, timerPaused, timerResumed, zoneEntered, zoneLeft
    case meetingBegan, meetingEnded, awayBegan, awayEnded, vpnConnected, vpnDisconnected
    /// Zdarzenia z eNGF.
    case protectionOn, protectionOff, lockdownOn, lockdownOff, profileChanged, findingAdded
    /// Nadeszła wiadomość (SMS albo iMessage).
    case received
    /// Przypomnienie: nadszedł termin albo zostało ukończone.
    case due, completed
    /// Nowa kopia w schowku.
    case copied
}

/// Odwołanie do elementu z listy: VPN (id usługi), kalendarz, aplikacja (bundle id), Bluetooth (adres).
public struct NamedRef: Hashable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public extension TextPattern {
    /// Czy tekst spełnia wzorzec (wielkość liter nie ma znaczenia).
    func matches(_ text: String) -> Bool {
        switch mode {
        case .contains: text.localizedCaseInsensitiveContains(value)
        case .prefix: text.lowercased().hasPrefix(value.lowercased())
        case .equals: text.caseInsensitiveCompare(value) == .orderedSame
        case .regex: text.range(of: value, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}

public struct TextPattern: Hashable, Sendable {
    public enum Mode: String, CaseIterable, Sendable { case contains, prefix, equals, regex }
    public var mode: Mode
    public var value: String
    public init(mode: Mode, value: String) {
        self.mode = mode
        self.value = value
    }
}

public struct CalendarTriggerSpec: Equatable, Sendable {
    public var calendars: [NamedRef]
    public var title: TextPattern?
    public var startOffset: Duration
    public var endOffset: Duration
    public var includeAllDay: Bool
    public init(
        calendars: [NamedRef], title: TextPattern? = nil, startOffset: Duration = .zero,
        endOffset: Duration = .zero, includeAllDay: Bool = false
    ) {
        self.calendars = calendars
        self.title = title
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.includeAllDay = includeAllDay
    }
}

public enum MusicField: String, CaseIterable, Sendable { case title, artist, album, genre }

/// Utwór, na który czeka wyzwalacz muzyczny: pole metadanych i wzorzec, który ma spełniać.
public struct MusicSpec: Hashable, Sendable {
    public var field: MusicField
    public var pattern: TextPattern
    public init(field: MusicField, pattern: TextPattern) {
        self.field = field
        self.pattern = pattern
    }
}

public enum CaptureKind: String, CaseIterable, Sendable { case camera, microphone, either }

public enum NetworkInterfaceKind: String, CaseIterable, Sendable { case internet, wifi, ethernet, cellular, loopback }

public enum PressureMetric: String, CaseIterable, Sendable { case thermal, memory }

/// Próg obciążenia systemu: stan termiczny (1 podwyższony, 2 poważny, 3 krytyczny) albo presja pamięci (1 ostrzeżenie, 2 krytyczna).
public struct PressureSpec: Hashable, Sendable {
    public var metric: PressureMetric
    public var level: Int
    public init(metric: PressureMetric, level: Int) {
        self.metric = metric
        self.level = level
    }
    public static func levels(_ metric: PressureMetric) -> ClosedRange<Int> { metric == .thermal ? 1...3 : 1...2 }
}

public enum ResourceMetric: String, CaseIterable, Sendable { case freeMemory, freeDisk }

/// Próg wolnych zasobów: odsetek dostępnej pamięci (1–99) albo wolne GB na dysku startowym (1–100000).
/// „Próg osiągnięty” = wartość spadła poniżej progu, „próg opuszczony” (odwrotnie) = wróciła na próg lub powyżej.
public struct ResourceSpec: Hashable, Sendable {
    public var metric: ResourceMetric
    public var threshold: Int
    public init(metric: ResourceMetric, threshold: Int) {
        self.metric = metric
        self.threshold = threshold
    }
    public static func limits(_ metric: ResourceMetric) -> ClosedRange<Int> { metric == .freeMemory ? 1...99 : 1...100_000 }
}

/// Wiadomość przychodząca: nadawcy (`id` = numer telefonu albo e-mail; `~fragment` pasuje do części identyfikatora) i opcjonalny wzorzec treści.
/// Bez wskazanych nadawców wyzwalacz działa tylko przy jawnym `anySender`: treść każdej wiadomości trafia wtedy do akcji.
public struct MessageSpec: Hashable, Sendable {
    public var senders: [NamedRef]
    public var anySender: Bool
    public var text: TextPattern?
    public init(senders: [NamedRef] = [], anySender: Bool = false, text: TextPattern? = nil) {
        self.senders = senders
        self.anySender = anySender
        self.text = text
    }

    public func matches(sender: String, text body: String) -> Bool {
        guard anySender || senders.contains(where: { Self.sameSender($0.id, sender) }) else { return false }
        if let text, !text.matches(body) { return false }
        return true
    }

    /// E-maile bez rozróżniania wielkości liter; numery po usunięciu odstępów, myślników i nawiasów, a numer bez kierunkowego
    /// pasuje do tego z kierunkowym (wspólny sufiks co najmniej 9 cyfr, żeby krótki ciąg nie łapał obcych numerów).
    static func sameSender(_ configured: String, _ actual: String) -> Bool {
        if configured.hasPrefix("~") {
            let fragment = String(configured.dropFirst())
            return !fragment.isEmpty && actual.localizedCaseInsensitiveContains(fragment)
        }
        let a = normalized(configured), b = normalized(actual)
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        guard !a.contains("@"), !b.contains("@") else { return false }
        let da = a.filter(\.isASCIIDigit), db = b.filter(\.isASCIIDigit)
        // Oba z kierunkowym (+48…, +44…): muszą być identyczne, inaczej numer z innego kraju o tej samej końcówce by pasował.
        if a.hasPrefix("+"), b.hasPrefix("+") { return da == db }
        return min(da.count, db.count) >= 9 && (da.hasSuffix(db) || db.hasSuffix(da))
    }

    private static func normalized(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("@") { return trimmed.lowercased() }
        return trimmed.filter { $0.isASCIIDigit || $0 == "+" }
    }
}

/// Przypomnienia: listy (`id` = identyfikator listy; puste = każda) i pora dla terminów bez godziny (minuty od północy).
public struct ReminderSpec: Hashable, Sendable {
    public static let defaultDayMinutes = 9 * 60
    public var lists: [NamedRef]
    public var dayMinutes: Int
    public init(lists: [NamedRef] = [], dayMinutes: Int = ReminderSpec.defaultDayMinutes) {
        self.lists = lists
        self.dayMinutes = dayMinutes
    }
}

/// Zmiana schowka. Bez `includeText` do akcji trafia tylko rodzaj danych, a treść nie jest czytana.
public struct ClipboardSpec: Hashable, Sendable {
    /// Aplikacja Hasła z macOS; inne menedżery haseł wskazuje użytkownik.
    public static let defaultIgnoredApps = [NamedRef(id: "com.apple.Passwords", name: "Passwords")]
    /// Aplikacje (`id` = bundle id), których kopie są pomijane.
    public var ignoredApps: [NamedRef]
    public var includeText: Bool
    public init(ignoredApps: [NamedRef] = [], includeText: Bool = false) {
        self.ignoredApps = ignoredApps
        self.includeText = includeText
    }
}

public enum AudioOutputKind: String, CaseIterable, Sendable { case any, bluetooth, headphones, airplay, builtin, usb }

/// Wyjście audio: rodzaj połączenia albo konkretne urządzenia (`id` = UID); lista urządzeń ma pierwszeństwo.
public struct AudioOutputSpec: Hashable, Sendable {
    public var kind: AudioOutputKind
    public var devices: [NamedRef]
    public init(kind: AudioOutputKind = .any, devices: [NamedRef] = []) {
        self.kind = kind
        self.devices = devices
    }
}

/// Wschód albo zachód słońca z przesunięciem w minutach (ujemne = przed).
public struct SunSpec: Hashable, Sendable {
    public var event: SunEvent
    public var offsetMinutes: Int
    public init(event: SunEvent, offsetMinutes: Int = 0) {
        self.event = event
        self.offsetMinutes = offsetMinutes
    }
}

public enum TriggerKind: Equatable, Sendable {
    case vpn(services: [NamedRef])
    case calendar(CalendarTriggerSpec)
    case app(apps: [NamedRef], delay: Duration)
    case power(batteryThreshold: Int?)
    case bluetooth(devices: [NamedRef])
    case window(app: NamedRef?, title: TextPattern)
    case sleepWake, screenLock, session, lid, appearance
    /// Monitory z listy (`id` = UUID wyświetlacza); pusta lista = dowolny monitor.
    case monitor(displays: [NamedRef])
    case time(TimeSchedule)
    /// Sieci Wi-Fi (`id` = SSID); pusta lista = dowolna.
    case wifi(networks: [NamedRef])
    case lan, focus
    case sun(SunSpec)
    /// Urządzenia USB (`id` = `vendor:product[:serial]`); pusta lista = dowolne.
    case usb(devices: [NamedRef])
    /// Zamontowane wolumeny (`id` = UUID albo ścieżka); pusta lista = dowolny.
    case volume(volumes: [NamedRef])
    /// Zdarzenia dźwięku; `minPlaying` to czas, przez jaki dźwięk musi trwać, zanim `startPlaying` się odpali.
    case audio(minPlaying: Duration)
    /// Kamery (`id` = UID urządzenia); pusta lista = dowolna.
    case camera(cameras: [NamedRef])
    case folder(path: String)
    case hotkey(HotKey)
    case music(MusicSpec)
    /// Przełączenie użytkownika, przełączenie Space, wygaszenie i wybudzenie ekranów.
    case activity
    case mouse(MouseMatch)
    case capture(CaptureKind)
    case network(NetworkInterfaceKind)
    /// Bezczynność użytkownika co najmniej `threshold` i powrót.
    case idle(threshold: Duration)
    /// „Co najmniej N monitorów jest podłączonych” (stan, nie zdarzenie per monitor).
    case displayCount(minimum: Int)
    case audioOutput(AudioOutputSpec)
    case pressure(PressureSpec)
    case resource(ResourceSpec)
    /// Wejście do okręgu na mapie i wyjście z niego (wymaga zgody na lokalizację).
    case place(PlaceRegion)
    /// Plik, którego treść (początek, do 1 MiB) pasuje do wzorca albo przestaje pasować.
    case fileContent(path: String, pattern: TextPattern)
    /// Urządzenie Bluetooth LE w zasięgu (po fragmencie nazwy z reklamy i sile sygnału). Skanowanie obciąża baterię.
    case bleNearby(BLENearbyMatch)
    /// Stan aplikacji Intermezzo odczytany z zewnątrz: przerwa i czuwanie.
    case intermezzo
    /// Stan zapory eNGF odczytany programem `engfctl`: ochrona, blokada ruchu, profil i nowe ustalenia.
    case engf
    /// Wiadomość przychodząca (SMS, iMessage) z listy nadawców; szczegół zdarzenia to treść, element to nadawca.
    case messageReceived(MessageSpec)
    /// Termin albo ukończenie przypomnienia; szczegół zdarzenia to tytuł, element to nazwa listy.
    case reminder(ReminderSpec)
    /// Nowa kopia w schowku; szczegół to rodzaj danych albo treść, element to aplikacja na wierzchu.
    case clipboard(ClipboardSpec)

    /// Czy szczegół zdarzenia może trafić do trwałego dziennika uruchomień. Treść wiadomości i schowka nigdy tam nie trafia.
    public var recordsDetail: Bool {
        switch self {
        case .messageReceived: return false
        case .clipboard(let spec): return !spec.includeText
        default: return true
        }
    }

    /// Nazwa typu w `triggers.yaml` (klucz `type:` i nazwa sekcji).
    public var typeName: String {
        switch self {
        case .vpn: "vpn"
        case .calendar: "calendar"
        case .app: "app"
        case .power: "power"
        case .bluetooth: "bluetooth"
        case .window: "window"
        case .sleepWake: "sleepWake"
        case .screenLock: "screenLock"
        case .session: "session"
        case .lid: "lid"
        case .appearance: "appearance"
        case .monitor: "monitor"
        case .time: "time"
        case .wifi: "wifi"
        case .lan: "lan"
        case .focus: "focus"
        case .sun: "sun"
        case .usb: "usb"
        case .volume: "volume"
        case .audio: "audio"
        case .camera: "camera"
        case .folder: "folder"
        case .hotkey: "hotkey"
        case .music: "music"
        case .activity: "activity"
        case .mouse: "mouse"
        case .capture: "capture"
        case .network: "network"
        case .idle: "idle"
        case .displayCount: "displayCount"
        case .audioOutput: "audioOutput"
        case .pressure: "pressure"
        case .resource: "resource"
        case .place: "place"
        case .fileContent: "fileContent"
        case .bleNearby: "bleNearby"
        case .intermezzo: "intermezzo"
        case .engf: "engf"
        case .messageReceived: "messageReceived"
        case .reminder: "reminder"
        case .clipboard: "clipboard"
        }
    }

    /// Zdarzenia dopuszczalne dla danego rodzaju.
    public var allowedEvents: Set<TriggerEvent> {
        switch self {
        case .vpn, .bluetooth: [.connected, .disconnected]
        case .calendar: [.started, .ended]
        case .app: [.launched, .quit, .activated, .deactivated]
        case .power: [.acAdapterConnected, .acAdapterDisconnected, .batteryAbove, .batteryBelow]
        case .window: [.matched, .unmatched]
        case .sleepWake: [.sleep, .wake]
        case .screenLock: [.locked, .unlocked]
        case .session: [.login, .logout]
        case .lid: [.open, .closed]
        case .appearance: [.light, .dark]
        case .monitor: [.connected, .disconnected]
        case .time(let schedule): [schedule.unit.event]
        case .wifi, .lan, .usb, .volume: [.connected, .disconnected]
        case .focus: [.focusOn, .focusOff]
        case .sun(let spec): [spec.event == .sunrise ? .sunrise : .sunset]
        case .audio: [.startPlaying, .stopPlaying, .startRecording, .stopRecording]
        case .camera: [.on, .off]
        case .folder: [.added, .modified, .removed]
        case .hotkey: [.pressed]
        case .music: [.trackStarted, .trackStopped]
        case .activity: [.userAway, .userReturn, .spaceChanged, .screensSleep, .screensWake]
        case .mouse: [.clicked]
        case .capture: [.on, .off]
        case .network, .displayCount, .audioOutput: [.connected, .disconnected]
        case .idle: [.idle, .returned]
        case .pressure, .resource: [.thresholdReached, .thresholdCleared]
        case .place: [.arrived, .left]
        case .fileContent: [.matched, .unmatched]
        case .bleNearby: [.inRange, .outOfRange]
        case .intermezzo:
            [.breakBegan, .breakFinished, .awakeOn, .awakeOff, .breakCompleted, .breakSkipped, .breakPostponed, .timerPaused, .timerResumed,
             .zoneEntered, .zoneLeft, .meetingBegan, .meetingEnded, .focusOn, .focusOff, .awayBegan, .awayEnded, .locked, .unlocked,
             .vpnConnected, .vpnDisconnected]
        case .engf: [.protectionOn, .protectionOff, .lockdownOn, .lockdownOff, .profileChanged, .findingAdded]
        case .messageReceived: [.received]
        case .reminder: [.due, .completed]
        case .clipboard: [.copied]
        }
    }
}

extension TimeSchedule.Unit {
    /// Słowo wejścia skrótu (jak w Shortery): jednostka powtarzania.
    public var event: TriggerEvent {
        switch self {
        case .minutes: .minute
        case .hours: .hour
        case .daily: .day
        case .weekly: .week
        }
    }
}

public struct ShortcutRef: Hashable, Sendable {
    public var name: String
    public var id: String?
    public init(name: String, id: String? = nil) {
        self.name = name
        self.id = id
    }
}

/// Szablon powiadomienia; tokeny `{event}`, `{detail}`, `{trigger}`.
public struct NotifyTemplate: Hashable, Sendable {
    public var title: String
    public var body: String
    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// Przeczytanie tekstu na głos (`say`). Tekst to szablon (tokeny jak w powiadomieniu: `{event}`, `{detail}`, `{item}`, `{trigger}`);
/// głos (nazwa z `say -v ?`) i wyjście audio (`device.id` = UID) są opcjonalne. Wybrane wyjście, którego akurat nie ma, oznacza ciszę.
public struct SpeakTemplate: Hashable, Sendable {
    public var text: String
    public var voice: String?
    public var device: NamedRef?
    public init(text: String, voice: String? = nil, device: NamedRef? = nil) {
        self.text = text
        self.voice = voice
        self.device = device
    }
}

public struct TriggerAction: Equatable, Sendable {
    public var shortcut: ShortcutRef?
    public var notify: NotifyTemplate?
    /// Polecenie dla Intermezzo (ścieżka po `intermezzo://`, zob. `IntermezzoCommand`).
    public var intermezzo: String?
    /// Polecenie dla eNGF (zob. `EngfCommand`).
    public var engf: String?
    public var speak: SpeakTemplate?
    public init(shortcut: ShortcutRef? = nil, notify: NotifyTemplate? = nil, intermezzo: String? = nil, engf: String? = nil, speak: SpeakTemplate? = nil) {
        self.shortcut = shortcut
        self.notify = notify
        self.intermezzo = intermezzo
        self.engf = engf
        self.speak = speak
    }

    /// Akcja bez żadnego z elementów nic nie robi, więc plik jej nie dopuszcza.
    public var isEmpty: Bool { shortcut == nil && notify == nil && intermezzo == nil && engf == nil && speak == nil }
}

public struct Trigger: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var group: String?
    public var enabled: Bool
    public var runWhenLocked: Bool
    public var cooldown: Duration
    public var kind: TriggerKind
    public var events: Set<TriggerEvent>
    public var includeDetail: Bool
    public var defaultAction: TriggerAction?
    public var eventActions: [TriggerEvent: TriggerAction]

    public init(
        id: UUID = UUID(), name: String, group: String? = nil, enabled: Bool = true,
        runWhenLocked: Bool = true, cooldown: Duration = .zero, kind: TriggerKind,
        events: Set<TriggerEvent>, includeDetail: Bool = false,
        defaultAction: TriggerAction? = nil, eventActions: [TriggerEvent: TriggerAction] = [:]
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.enabled = enabled
        self.runWhenLocked = runWhenLocked
        self.cooldown = cooldown
        self.kind = kind
        self.events = events
        self.includeDetail = includeDetail
        self.defaultAction = defaultAction
        self.eventActions = eventActions
    }

    /// Akcja zdarzenia, a gdy jej nie ma, akcja domyślna.
    public func action(for event: TriggerEvent) -> TriggerAction? {
        eventActions[event] ?? defaultAction
    }

    public var allowedEvents: Set<TriggerEvent> { kind.allowedEvents }
}

private extension Character {
    /// Tylko 0–9: `isNumber` przepuszcza też cyfry arabskie, dewanagari i ułamki.
    var isASCIIDigit: Bool { isASCII && isNumber }
}
