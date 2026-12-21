import Carbon.HIToolbox
import CoreServices
import Foundation
import AutoMateCore

// MARK: - Skrót klawiszowy

/// Globalny skrót klawiszowy. `modifiers` to maska własna (⌘ 1, ⇧ 2, ⌥ 4, ⌃ 8), niezależna od Carbon i AppKit.
public struct HotKey: Hashable, Sendable {
    public static let command = 1, shift = 2, option = 4, control = 8
    public var keyCode: Int
    public var modifiers: Int
    /// Napis do pokazania, np. „⌃⌥⌘K”.
    public var label: String
    public init(keyCode: Int, modifiers: Int, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }
}

/// Granica z systemem: rejestracja globalnych skrótów. `onPress` dostaje nazwę wyzwalacza.
public protocol HotkeyProviding: Sendable {
    /// Rzuca `HotkeyError`, gdy skrót jest zajęty albo rejestracja się nie udała (wtedy nic nie zostaje zarejestrowane).
    func register(_ hotkeys: [String: HotKey], onPress: @escaping @Sendable (String) -> Void) throws
    /// Idempotentne.
    func unregister()
}

public enum HotkeyError: Error, Equatable, Sendable {
    case taken(String)
    case failed(String)
}

/// `hotkey.<nazwa>.count`: licznik naciśnięć każdego skrótu. Lista skrótów jest stała (zmiana = nowe źródło).
public final class HotkeySource: EventSource, @unchecked Sendable {
    public let id = "hotkey"
    public let provides: Set<StateKey> = ["hotkey.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let hotkeys: [String: HotKey]
    private let provider: any HotkeyProviding
    private let lock = NSLock()
    private var counts: [String: Int]

    public init(hotkeys: [String: HotKey], provider: any HotkeyProviding) {
        self.hotkeys = hotkeys
        self.provider = provider
        self.counts = hotkeys.mapValues { _ in 0 }
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        do {
            try provider.register(hotkeys) { [weak self] name in
                guard let self else { return }
                let count = self.lock.withLock { () -> Int in
                    self.counts[name, default: 0] += 1
                    return self.counts[name] ?? 0
                }
                emit(StateUpdate(set: [HotkeyKeys.count(name): .int(count)]))
            }
        } catch HotkeyError.taken(let label) {
            throw SourceError.unavailable(L("skrót \(label) jest już zajęty przez inną aplikację"))
        } catch HotkeyError.failed(let reason) {
            throw SourceError.unavailable(reason)
        }
    }

    public func stop() async { provider.unregister() }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock { Dictionary(uniqueKeysWithValues: counts.map { (HotkeyKeys.count($0.key), .int($0.value)) }) }
    }
}

/// Carbon `RegisterEventHotKey`: nie wymaga żadnej zgody i działa także w aplikacji bez okna. Wywołania Carbona
/// idą na głównym wątku, gdzie działa pętla zdarzeń aplikacji.
public final class SystemHotkeyProvider: HotkeyProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var names: [UInt32: [String]] = [:]
    private var onPress: (@Sendable (String) -> Void)?

    public init() {}

    static func carbonModifiers(_ mask: Int) -> UInt32 {
        var out: UInt32 = 0
        if mask & HotKey.command != 0 { out |= UInt32(cmdKey) }
        if mask & HotKey.shift != 0 { out |= UInt32(shiftKey) }
        if mask & HotKey.option != 0 { out |= UInt32(optionKey) }
        if mask & HotKey.control != 0 { out |= UInt32(controlKey) }
        return out
    }

    public func register(_ hotkeys: [String: HotKey], onPress: @escaping @Sendable (String) -> Void) throws {
        unregister()
        if hotkeys.isEmpty { return }
        var failure: HotkeyError?
        let work = { [self] in
            lock.withLock { self.onPress = onPress }
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            var installed: EventHandlerRef?
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
                guard let event, let refcon else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                Unmanaged<SystemHotkeyProvider>.fromOpaque(refcon).takeUnretainedValue().pressed(id.id)
                return noErr
            }, 1, &spec, refcon, &installed)
            guard status == noErr else { failure = .failed(L("nie można założyć nasłuchu skrótów klawiszowych")); return }
            lock.withLock { handler = installed }
            var nextID: UInt32 = 1
            // Dwa wyzwalacze z tą samą kombinacją: system pozwala zarejestrować ją raz na proces (drugie wywołanie zwraca
            // `eventHotKeyExistsErr` i wyłączyłoby wszystkie skróty), więc rejestrujemy raz, a naciśnięcie obsługuje obie nazwy.
            let grouped = Dictionary(grouping: hotkeys.sorted(by: { $0.key < $1.key }), by: { "\($0.value.keyCode)|\($0.value.modifiers)" })
            for group in grouped.values.sorted(by: { ($0.first?.key ?? "") < ($1.first?.key ?? "") }) {
                guard let key = group.first?.value else { continue }
                var ref: EventHotKeyRef?
                let hotKeyID = EventHotKeyID(signature: OSType(0x61754D54), id: nextID)   // 'auMT'
                let result = RegisterEventHotKey(
                    UInt32(key.keyCode), Self.carbonModifiers(key.modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
                guard result == noErr, let ref else {
                    failure = result == OSStatus(eventHotKeyExistsErr) ? .taken(key.label) : .failed(L("nie można zarejestrować skrótu \(key.label)"))
                    return
                }
                lock.withLock { refs.append(ref); names[nextID] = group.map(\.key) }
                nextID += 1
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        if let failure {
            unregister()
            throw failure
        }
    }

    private func pressed(_ id: UInt32) {
        let (targets, callback) = lock.withLock { (names[id] ?? [], onPress) }
        for name in targets { callback?(name) }
    }

    public func unregister() {
        let work = { [self] in
            let (oldRefs, oldHandler) = lock.withLock { () -> ([EventHotKeyRef], EventHandlerRef?) in
                defer { refs = []; handler = nil; names = [:]; onPress = nil }
                return (refs, handler)
            }
            oldRefs.forEach { UnregisterEventHotKey($0) }
            if let oldHandler { RemoveEventHandler(oldHandler) }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }
}

// MARK: - Zawartość folderu

/// Granica z systemem: obserwacja jednego folderu. `onChanges` dostaje zmiany plików jednej partii.
public protocol FolderWatching: Sendable {
    /// Rzuca `SourceError.unavailable`, gdy folder nie istnieje lub nie da się go obserwować.
    func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch
}

public protocol FolderWatch: Sendable {
    /// Idempotentne.
    func cancel()
}

/// `folder.<nazwa>.last`: ostatnia partia zmian w folderze wyzwalacza (`FolderKeys`). Każda partia ma kolejny numer,
/// więc dwie identyczne zmiany po sobie to dwa różne stany. Lista folderów jest stała (zmiana = nowe źródło).
public final class FolderSource: EventSource, @unchecked Sendable {
    public let id = "folder"
    public let provides: Set<StateKey> = ["folder.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    private let folders: [String: String]
    private let watcher: any FolderWatching
    private let lock = NSLock()
    private var sequence: [String: Int]
    private var watches: [any FolderWatch] = []

    public init(folders: [String: String], watcher: any FolderWatching) {
        self.folders = folders
        self.watcher = watcher
        self.sequence = folders.mapValues { _ in 0 }
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        var started: [any FolderWatch] = []
        do {
            for (name, path) in folders.sorted(by: { $0.key < $1.key }) {
                started.append(try watcher.watch(path: path) { [weak self] changes in
                    guard let self, !changes.isEmpty else { return }
                    let value = self.lock.withLock { () -> String in
                        self.sequence[name, default: 0] += 1
                        return FolderKeys.encode(sequence: self.sequence[name] ?? 0, changes: changes)
                    }
                    emit(StateUpdate(set: [FolderKeys.last(name): .string(value)]))
                })
            }
        } catch {
            started.forEach { $0.cancel() }
            throw error
        }
        lock.withLock { watches = started }
    }

    public func stop() async {
        let old = lock.withLock { defer { watches = [] }; return watches }
        old.forEach { $0.cancel() }
    }

    public func snapshot() async -> [StateKey: StateValue] {
        lock.withLock {
            Dictionary(uniqueKeysWithValues: sequence.map {
                (FolderKeys.last($0.key), .string(FolderKeys.encode(sequence: $0.value, changes: [])))
            })
        }
    }
}

/// Co faktycznie obserwuje FSEvents: folder, a dla pojedynczego pliku jego folder nadrzędny z filtrem na ten plik
/// (FSEvents nie obserwuje samego pliku). Plik może jeszcze nie istnieć (czekamy na jego utworzenie).
public struct FolderTarget: Equatable, Sendable {
    public let watchPath: String
    /// Rzeczywista ścieżka pliku, na którą filtrować zdarzenia; `nil` = cały folder.
    public let onlyFile: String?

    public static func resolve(_ path: String, fileManager: FileManager = .default) -> FolderTarget? {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { return FolderTarget(watchPath: path, onlyFile: nil) }
        }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent()
        var parentIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory), parentIsDirectory.boolValue else {
            return nil
        }
        // FSEvents podaje ścieżki rzeczywiste (np. /private/var zamiast /var), więc filtr liczymy od rzeczywistego folderu.
        // `URL.resolvingSymlinksInPath` zdejmuje przedrostek /private, więc tu musi być `realpath`.
        let real = (Self.realPath(parent.path) as NSString).appendingPathComponent(url.lastPathComponent)
        return FolderTarget(watchPath: parent.path, onlyFile: real)
    }

    public static func realPath(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buffer) != nil else { return path }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// FSEvents na poziomie plików. Zmiany plików pliku `.DS_Store` są pomijane (Finder zapisuje go sam).
public struct SystemFolderWatcher: FolderWatching {
    public enum Mode: Sendable {
        /// Wyzwalacze: zwykłe pliki z rodzajem zmiany (dodany, zmieniony, usunięty).
        case files
        /// Tylko sygnał „coś się zmieniło” (pusta lista zmian), zdarzenia na poziomie katalogów, bez przeglądania folderu na starcie.
        /// Dla odbiorców, którym wystarczy sygnał (Wiadomości: folder z tysiącami załączników).
        case signalOnly
        /// Reguły plikowe: jak `files`, a do tego foldery, zmiany tagów i atrybutów oraz prośba o ponowny przegląd całości
        /// (zmiana o ścieżce obserwowanego folderu), gdy system zgubił zdarzenia.
        case fileRules
    }

    private let mode: Mode
    private var reportsFiles: Bool { mode != .signalOnly }

    public init(mode: Mode = .files) { self.mode = mode }
    public init(reportsFiles: Bool) { self.mode = reportsFiles ? .files : .signalOnly }

    public func watch(path: String, onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void) throws -> any FolderWatch {
        guard let target = FolderTarget.resolve(path) else {
            throw SourceError.unavailable(L("folder „\(path)” nie istnieje"))
        }
        let path = target.watchPath
        let only = target.onlyFile
        let box = FSEventsBox(onChanges: onChanges, only: only, mode: mode, root: FolderTarget.realPath(path))
        // Plik istniejący przed startem jest „znany”: edytory zapisują przez plik tymczasowy i `rename`, co FSEvents oznacza
        // flagą zmiany nazwy, a bez tego pierwszy zapis byłby zgłoszony jako `added` zamiast `modified`.
        if !reportsFiles {
            // bez przeglądania: lista zmian nie jest potrzebna
        } else if let only {
            if FileManager.default.fileExists(atPath: only) { box.classifier.seed(only) }
        } else {
            box.classifier.seedExisting(in: FolderTarget.realPath(path))           // FSEvents podaje ścieżki rzeczywiste
        }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            // Strumień trzyma `box` do własnego zwolnienia: callback w trakcie wykonania nie trafi na zwolniony obiekt.
            retain: { info in
                if let info { _ = Unmanaged<FSEventsBox>.fromOpaque(info).retain() }
                return info
            },
            release: { info in
                if let info { Unmanaged<FSEventsBox>.fromOpaque(info).release() }
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let box = Unmanaged<FSEventsBox>.fromOpaque(info).takeUnretainedValue()
            guard box.mode != .signalOnly else {
                if count > 0 { box.onChanges([]) }
                return
            }
            // Z flagą `UseCFTypes` ścieżki przychodzą jako `CFArray` napisów (bez niej to tablica napisów C).
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var changes: [FolderKeys.Change] = []
            for index in 0..<min(count, list.count) {
                let path = list[index]
                if box.mode == .fileRules, let extra = box.fileRulesChange(path: path, flags: flags[index]) {
                    changes.append(extra)
                    continue
                }
                guard (path as NSString).lastPathComponent != ".DS_Store", box.only == nil || path == box.only,
                      let kind = box.classifier.classify(
                        path: path, flags: flags[index], exists: FileManager.default.fileExists(atPath: path))
                else { continue }
                changes.append(.init(path: path, kind: kind))
            }
            if !changes.isEmpty { box.onChanges(changes) }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
            FSEventStreamCreateFlags(
                (reportsFiles ? kFSEventStreamCreateFlagFileEvents : 0) | kFSEventStreamCreateFlagNoDefer
                    | kFSEventStreamCreateFlagUseCFTypes))
        else { throw SourceError.unavailable(L("nie można obserwować folderu „\(path)”")) }
        let queue = DispatchQueue(label: "pl.automate.folder")
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            throw SourceError.unavailable(L("nie można obserwować folderu „\(path)”"))
        }
        return FSEventsWatch(stream: stream, box: box)
    }
}

private final class FSEventsBox: @unchecked Sendable {
    let onChanges: @Sendable ([FolderKeys.Change]) -> Void
    /// Rzeczywista ścieżka jedynego pliku, który nas obchodzi (`nil` = cały folder).
    let only: String?
    let mode: SystemFolderWatcher.Mode
    /// Rzeczywista ścieżka obserwowanego folderu (FSEvents podaje takie).
    let root: String
    let classifier = FolderChangeClassifier()
    init(onChanges: @escaping @Sendable ([FolderKeys.Change]) -> Void, only: String?, mode: SystemFolderWatcher.Mode, root: String) {
        self.onChanges = onChanges
        self.only = only
        self.mode = mode
        self.root = root
    }

    static let rescanFlags = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
    static let metadataFlags = UInt32(kFSEventStreamEventFlagItemXattrMod | kFSEventStreamEventFlagItemInodeMetaMod
        | kFSEventStreamEventFlagItemFinderInfoMod)

    /// Zdarzenia ważne tylko dla reguł plikowych; `nil` = zwykła klasyfikacja pliku.
    func fileRulesChange(path: String, flags: UInt32) -> FolderKeys.Change? {
        if flags & Self.rescanFlags != 0 { return .init(path: root, kind: .modified) }        // zgubione zdarzenia: przegląd całości
        if flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 {
            guard path != root, FileManager.default.fileExists(atPath: path) else { return nil }
            return .init(path: path, kind: .modified)                                       // folder dodany, przemianowany, otagowany
        }
        let classified = flags & (FolderChangeClassifier.created | FolderChangeClassifier.removed | FolderChangeClassifier.renamed
            | FolderChangeClassifier.modified)
        if classified == 0, flags & Self.metadataFlags != 0, FileManager.default.fileExists(atPath: path) {
            return .init(path: path, kind: .modified)                                       // same tagi lub atrybuty
        }
        return nil
    }
}

/// Zamienia flagi FSEvents na `added`/`modified`/`removed`. FSEvents zostawia na ścieżce flagę utworzenia także przy
/// późniejszych zmianach (flagi sumują się w oknie historii), więc pamięta ścieżki już zgłoszone jako dodane:
/// ponowna flaga utworzenia na znanej ścieżce to zmiana, a nie nowy plik.
public final class FolderChangeClassifier: @unchecked Sendable {
    private static let limit = 20_000
    private let lock = NSLock()
    private var known: Set<String> = []

    public init() {}

    /// Oznacza ścieżkę jako już istniejącą (zob. `SystemFolderWatcher.watch`).
    public func seed(_ path: String) { lock.withLock { _ = known.insert(path) } }

    /// Zapamiętuje pliki, które już leżą w folderze (z podfolderami, bez wnętrza pakietów; najwyżej `limit` elementów). Bez tego
    /// zapis istniejącego dokumentu przez plik tymczasowy i `rename` był zgłaszany jako „dodany”.
    public func seedExisting(in folder: String) {
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsPackageDescendants]) else { return }
        var paths: [String] = []
        for case let url as URL in enumerator {
            guard paths.count < Self.limit else { break }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { paths.append(url.path) }
        }
        lock.withLock { known.formUnion(paths) }
    }

    public static let created = UInt32(kFSEventStreamEventFlagItemCreated)
    public static let removed = UInt32(kFSEventStreamEventFlagItemRemoved)
    public static let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
    public static let modified = UInt32(kFSEventStreamEventFlagItemModified)
    public static let isFile = UInt32(kFSEventStreamEventFlagItemIsFile)

    /// `nil`, gdy zdarzenie nie dotyczy zwykłego pliku albo nie niesie zmiany, którą śledzimy.
    public func classify(path: String, flags: UInt32, exists: Bool) -> FolderKeys.Change.Kind? {
        guard flags & Self.isFile != 0 else { return nil }
        return lock.withLock {
            if flags & Self.removed != 0, !exists {
                known.remove(path)
                return .removed
            }
            if flags & (Self.created | Self.renamed) != 0 {
                guard exists else {
                    known.remove(path)
                    return .removed
                }
                if known.contains(path) { return .modified }
                if known.count >= Self.limit { known.removeAll() }
                known.insert(path)
                return .added
            }
            return flags & Self.modified != 0 ? .modified : nil
        }
    }
}

private final class FSEventsWatch: FolderWatch, @unchecked Sendable {
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private let box: FSEventsBox

    init(stream: FSEventStreamRef, box: FSEventsBox) {
        self.stream = stream
        self.box = box
    }

    func cancel() {
        let old = lock.withLock { defer { stream = nil }; return stream }
        guard let old else { return }
        FSEventStreamStop(old)
        FSEventStreamInvalidate(old)
        FSEventStreamRelease(old)
    }

    deinit { cancel() }
}
