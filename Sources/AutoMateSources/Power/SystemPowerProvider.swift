import Foundation
import IOKit.ps
import notify
import AutoMateCore

/// Produkcyjny dostawca zasilania: IOKit (`IOPS*`) do odczytu, powiadomienia `notify` (bez runloopów)
/// na zmianę źródła i poziomu oraz `NSProcessInfoPowerStateDidChange` na tryb niskiego zużycia.
/// Stan zmienny tylko pod `lock`; `onChange` leci przez serialną kolejkę.
public final class SystemPowerProvider: PowerProviding, @unchecked Sendable {
    private static let notifyNames = [
        "com.apple.system.powersources.source",
        "com.apple.system.powersources.percent",
        "com.apple.system.powersources.timeremaining",
    ]

    private let queue = DispatchQueue(label: "autoMate.power.notify")
    private let lock = NSLock()
    private var tokens: [Int32] = []
    private var observer: (any NSObjectProtocol)?

    public init() {}

    public func snapshot() -> PowerSnapshot {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        var level: Int?
        var charging = false
        for entry in list {
            guard let description = IOPSGetPowerSourceDescription(info, entry)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            if let current = description[kIOPSCurrentCapacityKey] as? Int,
               let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 {
                level = Swift.min(100, Swift.max(0, current * 100 / max))
            }
            charging = (description[kIOPSIsChargingKey] as? Bool) ?? false
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let source: PowerSnapshot.Source = switch providing {
        case kIOPSBatteryPowerValue: .battery
        case "UPS Power": .ups
        default: .ac
        }
        return PowerSnapshot(
            source: source, isCharging: charging, batteryLevel: level,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        var registered: [Int32] = []
        for name in Self.notifyNames {
            var token: Int32 = 0
            guard notify_register_dispatch(name, &token, queue, { _ in onChange() }) == NOTIFY_STATUS_OK else {
                registered.forEach { notify_cancel($0) }
                throw SourceError.unavailable("notify \(name)")
            }
            registered.append(token)
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil
        ) { [queue] _ in queue.async { onChange() } }
        lock.withLock {
            tokens = registered
            self.observer = observer
        }
    }

    public func stop() {
        let (old, observer) = lock.withLock { () -> ([Int32], (any NSObjectProtocol)?) in
            defer { tokens = []; self.observer = nil }
            return (tokens, self.observer)
        }
        old.forEach { notify_cancel($0) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
