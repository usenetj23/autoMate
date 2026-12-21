import AppKit
import Foundation
import IOKit
import IOKit.usb
import AutoMateCore

/// `usb.devices`: zbiór `id\tnazwa` (id = `vendor:product[:numer seryjny]`). Zdarzeniowo przez powiadomienia IOKit.
/// Huby i urządzenia wbudowane są pomijane: „dowolne urządzenie” miałoby inaczej odpalać skrypty przy każdym
/// wewnętrznym urządzeniu.
public final class SystemUSBProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var onChange: (@Sendable () -> Void)?
    /// Kolejka szeregowa callbacków IOKit; zwolnienie `self` po `stop()` idzie przez nią (zob. `SystemLidProvider`).
    private let callbackQueue = DispatchQueue(label: "pl.automate.usb", qos: .utility)

    public init() {}

    public struct Device: Hashable, Sendable {
        public let id: String
        public let name: String
        public let categories: [UsbCategory]
        public var category: UsbCategory { categories[0] }
        /// Trzeci człon elementu `usb.devices`: kategorie po przecinku.
        public var categoryField: String { categories.map(\.rawValue).joined(separator: ",") }
    }

    private static func interfaces(of service: io_service_t) -> [UsbCategory.Interface] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [UsbCategory.Interface] = []
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            func value(_ key: String) -> Int? {
                (IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()) as? Int
            }
            guard let cls = value("bInterfaceClass") else { continue }
            out.append(UsbCategory.Interface(interfaceClass: cls, subclass: value("bInterfaceSubClass") ?? 0, protocolCode: value("bInterfaceProtocol") ?? 0))
        }
        return out
    }

    public static func connected() -> [Device] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [Device] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if (property("bDeviceClass") as? Int) == 9 { continue }              // huby
            if (property("Built-In") as? Bool) == true { continue }
            guard let vendor = property("idVendor") as? Int, let product = property("idProduct") as? Int else { continue }
            var id = String(format: "%04x:%04x", vendor, product)
            if let serial = property("USB Serial Number") as? String, !serial.isEmpty { id += ":\(serial)" }
            let name = (property("USB Product Name") as? String) ?? (property("kUSBProductString") as? String) ?? id
            var interfaces = interfaces(of: service)
            // Urządzenie bez osobnych interfejsów deklaruje klasę wprost (np. pamięć masowa na poziomie urządzenia).
            if let deviceClass = property("bDeviceClass") as? Int, deviceClass != 0 {
                interfaces.append(UsbCategory.Interface(interfaceClass: deviceClass))
            }
            out.append(Device(id: id, name: name, categories: UsbCategory.categories(vendor: vendor, name: name, interfaces: interfaces)))
        }
        return out
    }

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.usbDevices: .set(Set(Self.connected().map { MonitorElement.encode(uuid: $0.id, name: $0.name, category: $0.categoryField) }))]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        guard let newPort = IONotificationPortCreate(kIOMainPortDefault) else {
            throw SourceError.unavailable(L("nie można nasłuchiwać urządzeń USB"))
        }
        IONotificationPortSetDispatchQueue(newPort, callbackQueue)
        let refcon = Unmanaged.passRetained(self).toOpaque()                   // zwalniane w `stop()` albo przy porażce niżej
        var armed: [io_iterator_t] = []
        for notificationType in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                newPort, notificationType, IOServiceMatching("IOUSBHostDevice"),
                { refcon, iterator in
                    // Opróżnienie iteratora uzbraja następne powiadomienie.
                    while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
                    guard let refcon else { return }
                    Unmanaged<SystemUSBProvider>.fromOpaque(refcon).takeUnretainedValue().changed()
                }, refcon, &iterator)
            guard result == KERN_SUCCESS else {
                armed.forEach { IOObjectRelease($0) }
                IONotificationPortDestroy(newPort)
                callbackQueue.async { Unmanaged<SystemUSBProvider>.fromOpaque(refcon).release() }
                throw SourceError.unavailable(L("nie można nasłuchiwać urządzeń USB"))
            }
            while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
            armed.append(iterator)
        }
        lock.withLock {
            port = newPort
            iterators = armed
            self.onChange = onChange
        }
    }

    private func changed() { lock.withLock { onChange }?() }

    public func stop() {
        let (oldPort, oldIterators) = lock.withLock { () -> (IONotificationPortRef?, [io_iterator_t]) in
            defer { port = nil; iterators = []; onChange = nil }
            return (port, iterators)
        }
        oldIterators.forEach { IOObjectRelease($0) }
        if let oldPort {
            IONotificationPortDestroy(oldPort)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            callbackQueue.async { Unmanaged<SystemUSBProvider>.fromOpaque(refcon).release() }   // równoważy `passRetained`
        }
    }
}

/// `volume.mounted`: zbiór `id\tnazwa` zamontowanych wolumenów zewnętrznych i sieciowych (id = UUID wolumenu
/// albo ścieżka). Dyski wewnętrzne i systemowe są pomijane.
public final class SystemVolumeProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [any NSObjectProtocol] = []
    private static let queue = DispatchQueue(label: "pl.automate.volumes", qos: .utility)

    public init() {}

    public struct Volume: Hashable, Sendable {
        public let id: String
        public let name: String
    }

    public static func mounted() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard url.path != "/", let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let isInternal = values.volumeIsInternal ?? true
            let isLocal = values.volumeIsLocal ?? true
            guard !isInternal || !isLocal else { return nil }
            return Volume(id: values.volumeUUIDString ?? url.path, name: values.volumeName ?? url.lastPathComponent)
        }
    }

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.volumes: .set(Set(Self.mounted().map { MonitorElement.encode(uuid: $0.id, name: $0.name) }))]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        let tokens = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
            // Powiadomienia NSWorkspace przychodzą na głównym wątku, a odczyt wolumenów sieciowych potrafi czekać na serwer.
            center.addObserver(forName: name, object: nil, queue: nil) { _ in Self.queue.async { onChange() } }
        }
        lock.withLock { observers = tokens }
    }

    public func stop() {
        let tokens = lock.withLock { defer { observers = [] }; return observers }
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}
