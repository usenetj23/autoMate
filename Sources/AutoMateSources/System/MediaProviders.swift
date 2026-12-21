import CoreAudio
import CoreMediaIO
import Foundation
import AutoMateCore

/// `camera.running`: zbiór `uid\tnazwa` kamer, z których korzysta teraz jakaś aplikacja (`DeviceIsRunningSomewhere`).
/// Nie otwiera kamery i nie wymaga zgody na kamerę: czyta tylko stan urządzenia. Zdarzeniowo przez nasłuch CoreMediaIO.
public final class SystemCameraProvider: SystemStateProviding, @unchecked Sendable {
    public struct Camera: Hashable, Sendable {
        public let id: String
        public let name: String
        let object: CMIOObjectID
    }

    private let lock = NSLock()
    /// Przebudowa listenerów i `stop()` idą jedna po drugiej (zob. `rebuild`).
    private let rebuildLock = NSLock()
    private let queue = DispatchQueue(label: "pl.automate.camera")
    /// Przebudowa nasłuchu po zmianie listy urządzeń idzie tu, a nie na kolejce listenerów: blok listenera nigdy nie czeka na
    /// `rebuildLock`, który `stop()` trzyma w trakcie `…RemovePropertyListenerBlock` (usuwanie może czekać na trwający blok).
    private let control = DispatchQueue(label: "pl.automate.camera.control")
    private var onChange: (@Sendable () -> Void)?
    private var listeners: [(CMIOObjectID, CMIOObjectPropertyAddress, CMIOObjectPropertyListenerBlock)] = []

    public init() {}

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    public static func devices() -> [Camera] {
        var address = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kCMIODevicePropertyDeviceUID) else { return nil }
            return Camera(id: uid, name: string(id, kCMIOObjectPropertyName) ?? uid, object: id)
        }
    }

    private static func string(_ object: CMIOObjectID, _ selector: Int) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &value) == 0 else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func isRunning(_ object: CMIOObjectID) -> Bool {
        var address = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var running: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == 0 else { return false }
        return running != 0
    }

    public func state() -> [StateKey: StateValue] {
        let running = Self.devices().filter { Self.isRunning($0.object) }
        return [SystemStateKeys.camerasRunning: .set(Set(running.map { MonitorElement.encode(uuid: $0.id, name: $0.name) }))]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        lock.withLock { self.onChange = onChange }
        rebuild()
    }

    /// Nasłuch na liście urządzeń i na stanie każdego z nich; po zmianie listy rejestracje powstają od nowa.
    private func rebuild() {
        // Serializacja z `stop()` i drugim `rebuild()` (wołanym z kolejki listenera): bez niej dwa równoległe przebudowania
        // nadpisują sobie `listeners`, a rejestracje dodane po `stop()` zostają bez właściciela.
        rebuildLock.lock()
        defer { rebuildLock.unlock() }
        guard lock.withLock({ onChange != nil }) else { return }
        removeListeners()
        var added: [(CMIOObjectID, CMIOObjectPropertyAddress, CMIOObjectPropertyListenerBlock)] = []
        let changed: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.lock.withLock({ self?.onChange })?() }
        let listChanged: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRebuild() }
        var devicesAddress = Self.address(kCMIOHardwarePropertyDevices)
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        if CMIOObjectAddPropertyListenerBlock(system, &devicesAddress, queue, listChanged) == 0 {
            added.append((system, devicesAddress, listChanged))
        }
        for camera in Self.devices() {
            var running = Self.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            if CMIOObjectAddPropertyListenerBlock(camera.object, &running, queue, changed) == 0 {
                added.append((camera.object, running, changed))
            }
        }
        lock.withLock { listeners = added }
    }

    private func scheduleRebuild() {
        control.async { [weak self] in
            guard let self else { return }
            self.rebuild()
            self.lock.withLock({ self.onChange })?()
        }
    }

    private func removeListeners() {
        let old = lock.withLock { defer { listeners = [] }; return listeners }
        for (object, address, block) in old {
            var address = address
            CMIOObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
    }

    public func stop() {
        rebuildLock.lock()
        defer { rebuildLock.unlock() }
        lock.withLock { onChange = nil }                        // najpierw „nieaktywny”, żeby spóźniony `rebuild` nic nie dodał
        removeListeners()
    }
}

/// Urządzenie wyjścia audio z rodzajem połączenia.
public struct AudioOutputInfo: Hashable, Sendable {
    public let uid: String
    public let name: String
    /// `headphones` (gniazdo słuchawkowe), `bluetooth`, `airplay`, `usb`, `builtin` albo `other`.
    public let transport: String

    public init(uid: String, name: String, transport: String) {
        self.uid = uid
        self.name = name
        self.transport = transport
    }

    /// Wartość klucza `audio.output`: `uid\tnazwa\trodzaj` (tabulator w nazwie zamieniany na spację).
    public var encoded: String { "\(uid)\t\(name.replacingOccurrences(of: "\t", with: " "))\t\(transport)" }

    public static func decode(_ value: String) -> AudioOutputInfo? {
        let parts = value.components(separatedBy: "\t")
        guard parts.count == 3, !parts[0].isEmpty else { return nil }
        return AudioOutputInfo(uid: parts[0], name: parts[1], transport: parts[2])
    }
}

public enum AudioTransport {
    /// 'hdpn': źródło danych „słuchawki” wbudowanego wyjścia.
    static let headphonesDataSource: UInt32 = 0x6864706E

    public static func classify(transport: UInt32, dataSource: UInt32?) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: dataSource == headphonesDataSource ? "headphones" : "builtin"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeAirPlay: "airplay"
        case kAudioDeviceTransportTypeUSB: "usb"
        default: "other"
        }
    }
}

/// `audio.playing` i `audio.recording`: czy domyślne urządzenie wyjścia/wejścia jest teraz używane przez jakąś
/// aplikację (`DeviceIsRunningSomewhere`). Zdarzeniowo przez nasłuch Core Audio; zmiana urządzenia domyślnego
/// przerejestrowuje nasłuch.
public final class SystemAudioProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    /// Przebudowa listenerów i `stop()` idą jedna po drugiej (zob. `rebuild`).
    private let rebuildLock = NSLock()
    private let queue = DispatchQueue(label: "pl.automate.audio")
    /// Przebudowa nasłuchu po zmianie listy urządzeń idzie tu, a nie na kolejce listenerów: blok listenera nigdy nie czeka na
    /// `rebuildLock`, który `stop()` trzyma w trakcie `…RemovePropertyListenerBlock` (usuwanie może czekać na trwający blok).
    private let control = DispatchQueue(label: "pl.automate.audio.control")
    private var onChange: (@Sendable () -> Void)?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init() {}

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = address(selector)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func isRunning(_ device: AudioObjectID?) -> Bool {
        guard let device else { return false }
        var address = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private static func scalar(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, output: Bool = false) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    public static func outputInfo(of device: AudioObjectID) -> AudioOutputInfo? {
        guard let uid = text(device, kAudioDevicePropertyDeviceUID) else { return nil }
        let transport = scalar(device, kAudioDevicePropertyTransportType) ?? 0
        let dataSource = scalar(device, kAudioDevicePropertyDataSource, output: true)
        return AudioOutputInfo(
            uid: uid, name: text(device, kAudioObjectPropertyName) ?? uid,
            transport: AudioTransport.classify(transport: transport, dataSource: dataSource))
    }

    /// Wszystkie urządzenia, które mają wyjście (do listy wyboru w formularzu).
    public static func outputDevices() -> [AudioOutputInfo] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            return outputInfo(of: id)
        }
    }

    public func state() -> [StateKey: StateValue] {
        let output = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        return [
            SystemStateKeys.audioPlaying: .bool(Self.isRunning(output)),
            SystemStateKeys.audioRecording: .bool(Self.isRunning(Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice))),
            SystemStateKeys.audioOutput: .string(output.flatMap(Self.outputInfo(of:))?.encoded ?? ""),
        ]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        lock.withLock { self.onChange = onChange }
        rebuild()
    }

    private func rebuild() {
        // Serializacja z `stop()` i drugim `rebuild()` (wołanym z kolejki listenera): bez niej dwa równoległe przebudowania
        // nadpisują sobie `listeners`, a rejestracje dodane po `stop()` zostają bez właściciela.
        rebuildLock.lock()
        defer { rebuildLock.unlock() }
        guard lock.withLock({ onChange != nil }) else { return }
        removeListeners()
        var added: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.lock.withLock({ self?.onChange })?() }
        let defaultChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRebuild() }
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            var address = Self.address(selector)
            if AudioObjectAddPropertyListenerBlock(system, &address, queue, defaultChanged) == noErr {
                added.append((system, address, defaultChanged))
            }
            if let device = Self.defaultDevice(selector) {
                var running = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
                if AudioObjectAddPropertyListenerBlock(device, &running, queue, changed) == noErr {
                    added.append((device, running, changed))
                }
                // Gniazdo słuchawkowe: urządzenie zostaje to samo, zmienia się źródło danych wyjścia.
                if selector == kAudioHardwarePropertyDefaultOutputDevice {
                    var source = AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput,
                        mElement: kAudioObjectPropertyElementMain)
                    if AudioObjectAddPropertyListenerBlock(device, &source, queue, changed) == noErr {
                        added.append((device, source, changed))
                    }
                }
            }
        }
        lock.withLock { listeners = added }
    }

    private func scheduleRebuild() {
        control.async { [weak self] in
            guard let self else { return }
            self.rebuild()
            self.lock.withLock({ self.onChange })?()
        }
    }

    private func removeListeners() {
        let old = lock.withLock { defer { listeners = [] }; return listeners }
        for (object, address, block) in old {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
    }

    public func stop() {
        rebuildLock.lock()
        defer { rebuildLock.unlock() }
        lock.withLock { onChange = nil }                        // najpierw „nieaktywny”, żeby spóźniony `rebuild` nic nie dodał
        removeListeners()
    }
}
