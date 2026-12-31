import AutoMateCore
import Foundation

public enum EngfKeys {
    public static let running: StateKey = "engf.running"
    public static let active: StateKey = "engf.active"
    public static let filter: StateKey = "engf.filter"
    public static let mode: StateKey = "engf.mode"
    public static let lockdown: StateKey = "engf.lockdown"
    public static let paused: StateKey = "engf.paused"
    public static let profile: StateKey = "engf.profile"
    public static let findings: StateKey = "engf.findings"
    public static let all: Set<StateKey> = [running, active, filter, mode, lockdown, paused, profile, findings]
}

/// Odpowiedź `engfctl status --json`.
public struct EngfStatus: Equatable, Sendable, Decodable {
    public var filter: String
    public var mode: String
    public var lockdown: Bool
    public var paused: Bool
    /// Pusty, gdy eNGF ukrywa treść (blokada ustawień).
    public var profile: String
    public var findings: Int
    /// Od eNGF 0.6: czy filtr stosuje reguły, które eNGF pokazuje. Starsze wersje tego nie podają.
    public var rulesInForce: Bool?

    private static let activeText = "Filter active"
    /// Filtr działa, nie jest wstrzymany i stosuje aktualne reguły.
    public var isActive: Bool { filter == Self.activeText && !paused && rulesInForce != false }

    /// Bez odpowiedzi eNGF istnieje tylko `engf.running`: brak klucza niczego nie odpala, więc zamknięcie okna eNGF
    /// nie udaje wyłączenia ochrony (filtr działa dalej bez aplikacji).
    public static func values(_ status: EngfStatus?) -> [StateKey: StateValue] {
        guard let status else { return [EngfKeys.running: .bool(false)] }
        var out: [StateKey: StateValue] = [
            EngfKeys.running: .bool(true), EngfKeys.active: .bool(status.isActive), EngfKeys.filter: .string(status.filter),
            EngfKeys.mode: .string(status.mode), EngfKeys.lockdown: .bool(status.lockdown), EngfKeys.paused: .bool(status.paused),
            EngfKeys.findings: .int(status.findings),
        ]
        if !status.profile.isEmpty { out[EngfKeys.profile] = .string(status.profile) }
        return out
    }
}

/// Stan eNGF czytany jego programem `engfctl` (wymaga włączenia w eNGF: Ustawienia, Prywatność i dane). Tylko odczyt, tylko na tym Macu.
/// eNGF nie wysyła powiadomień o zmianie stanu, więc odczyt jest co `interval`, a działa tylko, gdy istnieje taki wyzwalacz.
public final class SystemEngfProvider: SystemStateProviding, @unchecked Sendable {
    private let executable: String
    private let interval: TimeInterval
    private let limit: TimeInterval
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    public init(executable: String = EngfCommand.executable, interval: TimeInterval = 10, limit: TimeInterval = 3) {
        self.executable = executable
        self.interval = interval
        self.limit = limit
    }

    public func state() -> [StateKey: StateValue] { EngfStatus.values(read()) }

    /// Status w JSON ma kilka kilobajtów; więcej to błąd programu, nie stan.
    static let maxStatusBytes = 262_144

    private func read() -> EngfStatus? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["status", "--json"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Zawieszony program nie może zatrzymać odczytu: po `limit` jest kończony. Wyjście z limitem, a proces potomny trzymający
        // potok nie zawiesza odczytu (`CappedPipeReader`).
        let reader = CappedPipeReader(output.fileHandleForReading, limit: Self.maxStatusBytes)
        let stop = DispatchWorkItem { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit, execute: stop)
        process.waitUntilExit()
        stop.cancel()
        let data = reader.finish()
        guard process.terminationStatus == 0, !reader.wasTruncated else { return nil }
        return try? JSONDecoder().decode(EngfStatus.self, from: data)
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw SourceError.unavailable(L("eNGF nie jest zainstalowane w folderze Aplikacje"))
        }
        let created = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        created.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
        created.setEventHandler(handler: onChange)
        lock.withLock { timer = created }
        created.resume()
    }

    public func stop() {
        lock.withLock { defer { timer = nil }; return timer }?.cancel()
    }
}
