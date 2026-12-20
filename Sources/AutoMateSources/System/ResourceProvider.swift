import Foundation
import AutoMateCore

/// `resource.memory_free_percent` (0–100, odpowiednik „dostępnej pamięci”) i `resource.disk_free_gb` (wolne miejsce
/// na dysku startowym, w pełnych GB, z uwzględnieniem miejsca, które system może zwolnić).
/// Trzeci wyjątek od zakazu odpytywania (po skupieniu i bezczynności): system nie powiadamia o tych wartościach,
/// więc timer co `interval` działa tylko wtedy, gdy jakiś wyzwalacz zasobów istnieje (źródło jest leniwe).
public final class SystemResourceProvider: SystemStateProviding, @unchecked Sendable {
    public static let memoryKey: StateKey = "resource.memory_free_percent"
    public static let diskKey: StateKey = "resource.disk_free_gb"

    private let interval: TimeInterval
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    public init(interval: TimeInterval = 60) { self.interval = interval }

    /// `kern.memorystatus_level`: odsetek pamięci dostępnej dla aplikacji.
    static func readMemoryFreePercent() -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &value, &size, nil, 0) == 0 else { return nil }
        return Int(min(max(value, 0), 100))
    }

    static func readDiskFreeGB() -> Int? {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return Int(bytes / 1_000_000_000)
    }

    public func state() -> [StateKey: StateValue] {
        var out: [StateKey: StateValue] = [:]
        if let memory = Self.readMemoryFreePercent() { out[Self.memoryKey] = .int(memory) }
        if let disk = Self.readDiskFreeGB() { out[Self.diskKey] = .int(disk) }
        return out
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        let created = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        created.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(5))
        created.setEventHandler(handler: onChange)
        lock.withLock { timer = created }
        created.resume()
    }

    public func stop() {
        lock.withLock { defer { timer = nil }; return timer }?.cancel()
    }
}
