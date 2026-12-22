import Foundation
import AutoMateCore
import AutoMateSources

/// Para (nazwa, harmonogram) przekazywana do `TimeSource`; porównywalna, bo zmiana harmonogramów wymaga nowego źródła.
public struct TimeScheduleEntry: Hashable, Sendable {
    public let name: String
    public let schedule: TimeSchedule
}

extension Trigger {
    /// Klucze stanu, o które wyzwalacz prosi źródła (dzierżawa `retain`).
    public var demandedKeys: Set<StateKey> {
        switch kind {
        case .vpn: ["vpn.active"]
        case .calendar:
            calendarMatcher.map { [CalendarEvaluator.key($0, "events")] } ?? []
        case .app: ["app.running_all", "app.frontmost.bundle_id"]
        case .power: ["power.source", "power.battery_level"]
        case .bluetooth: ["bluetooth.addresses"]
        // Bez wskazanej aplikacji źródło `app` jest zbędne, więc nie startuje.
        case .window(let app, _): app == nil ? ["window.title"] : ["window.title", "app.frontmost.bundle_id"]
        case .sleepWake: [SystemStateKeys.sleepCount, SystemStateKeys.wakeCount]
        case .screenLock: [SystemStateKeys.screenLocked]
        case .session: [SystemStateKeys.loginCount, SystemStateKeys.logoutCount]
        case .lid: [SystemStateKeys.lidClosed]
        case .appearance: [SystemStateKeys.appearanceMode]
        case .monitor: [SystemStateKeys.monitors]
        case .time: timeEntry.map { [TimeSource.key($0.name)] } ?? []
        case .wifi: [SystemStateKeys.wifiSSID]
        case .lan: [SystemStateKeys.lanConnected]
        case .focus: [SystemStateKeys.focusActive]
        case .sun: staticSourceName.map { [TimeSource.key($0, source: "sun")] } ?? []
        case .usb: [SystemStateKeys.usbDevices]
        case .volume: [SystemStateKeys.volumes]
        case .engf: EngfKeys.all
        case .messageReceived: [MessagesSource.countKey, MessagesSource.lastKey]
        case .reminder: reminderMatch.map { [$0.dueKey, $0.completedKey] } ?? []
        case .clipboard: [ClipboardSource.countKey, ClipboardSource.lastKey]
        case .audio: [SystemStateKeys.audioPlaying, SystemStateKeys.audioRecording]
        case .camera: [SystemStateKeys.camerasRunning]
        case .folder: staticSourceName.map { [FolderKeys.last($0)] } ?? []
        case .hotkey: staticSourceName.map { [HotkeyKeys.count($0)] } ?? []
        case .music: [SystemStateKeys.musicTrack]
        case .activity:
            [SystemStateKeys.awayCount, SystemStateKeys.returnCount, SystemStateKeys.spaceCount,
             SystemStateKeys.screensSleepCount, SystemStateKeys.screensWakeCount]
        case .mouse: staticSourceName.map { [MouseSource.key($0)] } ?? []
        case .capture(let capture):
            switch capture {
            case .camera: [SystemStateKeys.camerasRunning]
            case .microphone: [SystemStateKeys.audioRecording]
            case .either: [SystemStateKeys.camerasRunning, SystemStateKeys.audioRecording]
            }
        case .network(let interface): [Self.networkKey(interface)]
        case .idle: staticSourceName.map { [IdleSource.key($0)] } ?? []
        case .displayCount: [SystemStateKeys.monitors]
        case .audioOutput: [SystemStateKeys.audioOutput]
        case .pressure(let spec): [spec.metric == .thermal ? SystemStateKeys.thermalLevel : SystemStateKeys.memoryPressure]
        case .resource(let spec): [Self.resourceKey(spec.metric)]
        case .place: staticSourceName.map { [PlaceSource.key($0)] } ?? []
        case .fileContent: staticSourceName.map { [FileContentSource.key($0)] } ?? []
        // wszystkie klucze czytane przez `TriggerDetector` dla Intermezzo (inaczej np. początek spotkania nie odpala)
        case .intermezzo:
            [IntermezzoSource.breakKey, IntermezzoSource.awakeKey, IntermezzoKeys.meeting, IntermezzoKeys.workZone, IntermezzoKeys.focus,
             IntermezzoKeys.away, IntermezzoKeys.screenLocked, IntermezzoKeys.vpn, IntermezzoKeys.timer,
             IntermezzoKeys.breaksCompleted, IntermezzoKeys.breaksSkipped, IntermezzoKeys.breaksPostponed]
        case .bleNearby: staticSourceName.map { [BLENearbySource.key($0)] } ?? []
        }
    }

    static func resourceKey(_ metric: ResourceMetric) -> StateKey {
        metric == .freeMemory ? SystemResourceProvider.memoryKey : SystemResourceProvider.diskKey
    }

    static func networkKey(_ interface: NetworkInterfaceKind) -> StateKey {
        switch interface {
        case .internet: SystemStateKeys.netInternet
        case .wifi: SystemStateKeys.netWiFi
        case .ethernet: SystemStateKeys.netEthernet
        case .cellular: SystemStateKeys.netCellular
        case .loopback: SystemStateKeys.netLoopback
        }
    }

    /// Nazwa wyzwalacza w kluczach źródeł ze stałą listą (`sun`, `folder`, `hotkey`); `nil` dla pozostałych rodzajów.
    public var staticSourceName: String? {
        switch kind {
        case .sun, .folder, .hotkey, .mouse, .idle, .place, .fileContent, .bleNearby, .reminder: "t-" + id.uuidString.lowercased()
        default: nil
        }
    }

    /// Opis wszystkiego, co źródło ze stałą listą (czas, słońce, folder, skrót klawiszowy) dostaje z wyzwalacza.
    /// Zmiana tego opisu wymaga nowego źródła, więc host wymienia wtedy demona w całości.
    public var staticSourceSignature: String? {
        switch kind {
        case .time(let schedule): "time|\(timeEntry?.name ?? "")|\(schedule)"
        case .sun(let spec): "sun|\(staticSourceName ?? "")|\(spec)"
        case .folder(let path): "folder|\(staticSourceName ?? "")|\(path)"
        case .hotkey(let key): "hotkey|\(staticSourceName ?? "")|\(key)"
        case .mouse(let match): "mouse|\(staticSourceName ?? "")|\(match)"
        case .idle(let threshold): "idle|\(staticSourceName ?? "")|\(threshold)"
        case .bleNearby(let match): "ble|\(staticSourceName ?? "")|\(match)"
        case .fileContent(let path, let pattern): "filecontent|\(staticSourceName ?? "")|\(path)|\(pattern)"
        // Same identyfikatory: zmiana nazwy listy nie wymaga nowego źródła.
        case .reminder(let spec): "reminder|\(staticSourceName ?? "")|\(spec.lists.map(\.id).sorted())|\(spec.dayMinutes)"
        // Źródło jest wspólne; zależy tylko od tego, czy ktoś chce treści.
        case .clipboard: "clipboard|\(readsClipboardText)"
        case .place(let region): "place|\(staticSourceName ?? "")|\(region)"
        default: nil
        }
    }

    /// Czy ten wyzwalacz wymaga czytania treści schowka (wyłączony jej nie potrzebuje).
    public var readsClipboardText: Bool {
        guard enabled, case .clipboard(let spec) = kind else { return false }
        return spec.includeText
    }

    /// Czego źródło przypomnień szuka dla tego wyzwalacza; `nil` dla innych rodzajów.
    public var reminderMatch: ReminderMatch? {
        guard case .reminder(let spec) = kind, let name = staticSourceName else { return nil }
        return ReminderMatch(name: name, lists: Set(spec.lists.map(\.id)), dayMinutes: spec.dayMinutes)
    }

    /// Harmonogram skompilowany z wyzwalacza czasu (nazwa to część klucza `time.<nazwa>.count`); `nil` dla innych rodzajów.
    public var timeEntry: TimeScheduleEntry? {
        guard case .time(let schedule) = kind else { return nil }
        return TimeScheduleEntry(name: "t-" + id.uuidString.lowercased(), schedule: schedule)
    }

    /// Identyfikatory źródeł dostarczających klucze wyzwalacza (pierwszy człon klucza, np. `window`).
    public var sourceIDs: Set<String> {
        Set(demandedKeys.map { String($0.raw.prefix { $0 != "." }) })
    }

    /// Dopasowanie kalendarza skompilowane ze specyfikacji; `nil` dla innych rodzajów.
    public var calendarMatcher: CalendarMatcher? {
        guard case .calendar(let spec) = kind else { return nil }
        var filter = CalendarFilter()
        filter.excludeAllDay = !spec.includeAllDay
        filter.excludeDeclined = true
        filter.excludeCancelled = true
        filter.excludeFree = false
        filter.calendars = spec.calendars.isEmpty ? nil : Set(spec.calendars.map(\.id))

        var contains: String?
        var regex: String?
        if let title = spec.title {
            switch title.mode {
            case .contains: contains = title.value
            case .prefix: regex = "^" + NSRegularExpression.escapedPattern(for: title.value)
            case .equals: regex = "^" + NSRegularExpression.escapedPattern(for: title.value) + "$"
            case .regex: regex = title.value
            }
        }
        return CalendarMatcher(
            name: "t-" + id.uuidString.lowercased(), titleContains: contains, titleRegex: regex,
            includeFree: true,
            startOffset: spec.startOffset, endOffset: spec.endOffset,
            filter: filter, publishesEvents: true)
    }
}
