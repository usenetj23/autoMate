import AutoMateCore
import AutoMateSources
import Foundation

/// Zmiany stanu w logu diagnostycznym. Dopóki log jest wyłączony, nie ma subskrypcji demona ani
/// formatowania zmian. Konsument kończy się razem ze strumieniem (`Daemon.stop()`), a wymiana demona lub
/// wyłączenie logu go anuluje, więc nic nie zostaje zawieszone.
public actor StateChangeLogger {
    private let write: @Sendable (String) -> Void
    private let subscribe: @Sendable (Daemon) async -> AsyncStream<StateChange>
    private var enabled: Bool
    private var current: Daemon?
    private var consumer: Task<Void, Never>?
    private var lastConsumer: Task<Void, Never>?

    public init(
        enabled: Bool, write: @escaping @Sendable (String) -> Void,
        subscribe: @escaping @Sendable (Daemon) async -> AsyncStream<StateChange> = { await $0.changes() }
    ) {
        self.enabled = enabled
        self.write = write
        self.subscribe = subscribe
    }

    /// Wołane przed startem nowego demona, żeby log objął też stan początkowy.
    public func attach(_ daemon: Daemon) async {
        current = daemon
        consumer?.cancel()
        consumer = nil
        if enabled { await startConsuming(daemon) }
    }

    /// Po włączeniu w trakcie pracy log obejmuje zmiany od tej chwili.
    public func setEnabled(_ enabled: Bool) async {
        self.enabled = enabled
        if !enabled {
            consumer?.cancel()
            consumer = nil
        } else if consumer == nil, let current {
            await startConsuming(current)
        }
    }

    /// Dla testów: czeka na koniec bieżącego lub ostatnio anulowanego konsumenta.
    func waitForConsumerEnd() async {
        await lastConsumer?.value
    }

    private func startConsuming(_ daemon: Daemon) async {
        let changes = await subscribe(daemon)
        let write = self.write
        let task = Task { [weak self] in
            for await change in changes {
                write(Self.describe(change))
            }
            // Bez anulowania koniec strumienia znaczy, że demon stanął: nie ma już czego subskrybować.
            if !Task.isCancelled { await self?.consumerFinished(daemon) }
        }
        consumer = task
        lastConsumer = task
    }

    /// Wiersz logu dla zmiany stanu. Klucze z treścią prywatną (wiadomości, tytuły okien, wydarzenia kalendarza) są ukryte: log
    /// diagnostyczny leży na dysku.
    static func describe(_ change: StateChange) -> String {
        let value = isPrivate(change.key)
            ? (change.new == nil ? "(brak)" : "(ukryte)")
            : change.new.map { String(describing: $0) } ?? "(brak)"
        return "stan \(change.key) = \(value) [\(change.sourceID)]"
    }

    /// Treść, miejsce i ścieżki: tytuły okien, wydarzenia, sieć Wi-Fi (zdradza miejsce), utwór, miejsca, zmiany w folderach
    /// (ścieżki plików) i treść pilnowanych plików.
    static func isPrivate(_ key: StateKey) -> Bool {
        key == MessagesSource.lastKey || key == ClipboardSource.lastKey || key == SystemStateKeys.wifiSSID
            || ["window.", "calendar.", "reminders.", "music.", "place.", "folder.", "filecontent."].contains { key.raw.hasPrefix($0) }
    }

    private func consumerFinished(_ daemon: Daemon) {
        guard current === daemon else { return }
        current = nil
        consumer = nil
    }
}
