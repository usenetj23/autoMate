import Foundation
import IOBluetooth
import AutoMateCore

/// Produkcyjny dostawca oparty o IOBluetooth. Powiadomienia o połączeniu są globalne, a o rozłączeniu
/// trzeba rejestrować per urządzenie — robimy to dla każdego aktualnie połączonego. IOBluetooth dostarcza
/// je na głównym runloopie (demon go uruchamia). Stan zmienny tylko pod `lock`.
public final class SystemBluetoothProvider: NSObject, BluetoothProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable () -> Void)?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]

    public override init() { super.init() }

    public func snapshot() -> BluetoothSnapshot {
        BluetoothSnapshot(connected: Self.connectedDevices().map {
            BluetoothDevice(name: $0.name, address: $0.addressString ?? "")
        }.filter { !$0.address.isEmpty })
    }

    public func pairedDevices() -> [BluetoothDevice] {
        ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).compactMap { device in
            guard let address = device.addressString, !address.isEmpty else { return nil }
            return BluetoothDevice(name: device.name, address: address)
        }
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        // Rejestracja na głównym wątku: `start` woła rejestr źródeł z wątku w tle bez działającego runloopu, a IOBluetooth
        // dostarcza powiadomienia przez runloop wątku rejestracji.
        let registered = Self.onMain { () -> Bool in
            guard let note = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:device:))) else {
                return false
            }
            lock.withLock {
                self.onChange = onChange
                connectNotification = note
            }
            watchDisconnects()
            return true
        }
        guard registered else { throw SourceError.unavailable("IOBluetooth") }
    }

    /// Wykonuje `work` na głównym wątku (od razu, gdy już na nim jesteśmy).
    private static func onMain<T>(_ work: () -> T) -> T {
        Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }

    public func stop() {
        let (connect, disconnects) = lock.withLock { () -> (IOBluetoothUserNotification?, [IOBluetoothUserNotification]) in
            defer { connectNotification = nil; disconnectNotifications = [:]; onChange = nil }
            return (connectNotification, Array(disconnectNotifications.values))
        }
        Self.onMain {
            connect?.unregister()
            disconnects.forEach { $0.unregister() }
        }
    }

    // MARK: -

    private static func connectedDevices() -> [IOBluetoothDevice] {
        ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).filter { $0.isConnected() }
    }

    /// Rejestruje powiadomienie o rozłączeniu dla połączonych urządzeń, które jeszcze go nie mają.
    private func watchDisconnects() {
        for device in Self.connectedDevices() {
            guard let address = device.addressString else { continue }
            let known = lock.withLock { disconnectNotifications[address] != nil }
            if known { continue }
            if let note = device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:))) {
                lock.withLock { disconnectNotifications[address] = note }
            }
        }
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        watchDisconnects()
        lock.withLock { onChange }?()
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let address = device.addressString {
            let old = lock.withLock { disconnectNotifications.removeValue(forKey: address) }
            old?.unregister()
        }
        lock.withLock { onChange }?()
    }
}
