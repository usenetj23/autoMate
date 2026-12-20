import Foundation

/// Tożsamość pliku niezależna od nazwy: trwały numer woluminu (z jego UUID, nie z `st_dev`, który zmienia się po restarcie) i numer i-węzła. Zmiana nazwy i przeniesienie w obrębie dysku jej nie zmieniają,
/// więc po niej rozpoznajemy „ten sam plik” (przypisanie dopasowań reguł, bezpieczne cofanie).
public struct FileIdentity: Equatable, Hashable, Sendable {
    public var device: Int64
    public var inode: UInt64

    public init(device: Int64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    /// W bazie i-węzeł jest zapisany bitowo jako `Int64`.
    var storedInode: Int64 { Int64(bitPattern: inode) }
    init(device: Int64, storedInode: Int64) { self.init(device: device, inode: UInt64(bitPattern: storedInode)) }

    /// Tożsamość istniejącego pliku z `lstat` (bez podążania za symlinkiem); `nil`, gdy pliku nie ma.
    public static func of(path: String) -> FileIdentity? {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        return FileIdentity(device: VolumeIdentifier.stableDevice(rawDevice: Int64(status.st_dev), path: path), inode: UInt64(status.st_ino))
    }
}

/// Co silnik pamięta o ścieżce.
public struct PathRecord: Equatable, Sendable {
    public var path: String
    public var folderID: UUID
    public var fingerprint: FileFingerprint?
    public var identity: FileIdentity?
    /// Ścieżka powstała w wyniku akcji (nowa nazwa, cel przeniesienia lub kopii): zdarzenie o niej nie uruchamia reguł.
    public var isOutput: Bool
    public var lastSeen: Date

    public init(
        path: String, folderID: UUID, fingerprint: FileFingerprint? = nil, identity: FileIdentity? = nil,
        isOutput: Bool = false, lastSeen: Date
    ) {
        self.path = path
        self.folderID = folderID
        self.fingerprint = fingerprint
        self.identity = identity
        self.isOutput = isOutput
        self.lastSeen = lastSeen
    }
}

public enum HistoryStatus: String, CaseIterable, Sendable {
    case applied, skipped, failed
    /// Zaplanowane w trybie podglądu (nic nie zmieniono).
    case previewed
    case undone
}

public struct HistoryEntry: Equatable, Sendable, Identifiable {
    /// `nil` przed zapisem.
    public var id: Int64?
    public var timestamp: Date
    /// Jeden przebieg dla jednego pliku (albo jedno „Uruchom teraz”) ma wspólny identyfikator: cofanie idzie partiami.
    public var batchID: UUID
    public var folderID: UUID
    public var ruleID: UUID
    public var ruleName: String
    /// `FileAction.kindName`.
    public var action: String
    public var sourcePath: String
    public var destinationPath: String?
    public var status: HistoryStatus
    public var message: String?
    /// Tożsamość pliku po akcji: przed cofnięciem sprawdzamy, czy pod ścieżką jest nadal ten sam plik.
    public var resultIdentity: FileIdentity?
    public var undoable: Bool
    /// Dane potrzebne do cofnięcia (np. poprzednie tagi); dla magazynu nieprzezroczysty tekst (JSON).
    public var undoPayload: String?

    public init(
        id: Int64? = nil, timestamp: Date, batchID: UUID, folderID: UUID, ruleID: UUID, ruleName: String, action: String,
        sourcePath: String, destinationPath: String? = nil, status: HistoryStatus, message: String? = nil,
        resultIdentity: FileIdentity? = nil, undoable: Bool = false, undoPayload: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.batchID = batchID
        self.folderID = folderID
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.action = action
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.status = status
        self.message = message
        self.resultIdentity = resultIdentity
        self.undoable = undoable
        self.undoPayload = undoPayload
    }
}

public struct HistoryFilter: Equatable, Sendable {
    public var folderID: UUID?
    public var ruleID: UUID?
    public var status: HistoryStatus?
    public var batchID: UUID?
    /// Dokładna ścieżka źródłowa albo docelowa.
    public var path: String?
    public var since: Date?
    public var until: Date?

    public init(
        folderID: UUID? = nil, ruleID: UUID? = nil, status: HistoryStatus? = nil, batchID: UUID? = nil, path: String? = nil,
        since: Date? = nil, until: Date? = nil
    ) {
        self.folderID = folderID
        self.ruleID = ruleID
        self.status = status
        self.batchID = batchID
        self.path = path
        self.since = since
        self.until = until
    }
}

/// Daty w bazie: UTC, ISO 8601 z milisekundami i stałą szerokością (`2026-11-06T12:00:00.123Z`), więc porządek tekstowy jest
/// chronologiczny niezależnie od strefy i zmiany czasu.
enum FileHistoryDates {
    /// `Date.ISO8601FormatStyle` jest typem wartościowym (bezpiecznym wątkowo), w odróżnieniu od `ISO8601DateFormatter`.
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: TimeZone(identifier: "UTC")!)

    static func format(_ date: Date) -> String {
        // Milisekundy zaokrąglone w dół: format i parsowanie dają ten sam instant (porównania w SQL są po tekście).
        let truncated = Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
        return style.format(truncated)
    }

    static func parse(_ text: String) -> Date? { try? style.parse(text) }
}

/// Wynik sprawdzenia jednej reguły na jednym pliku.
public enum RuleCheckOutcome: String, Sendable, Codable, CaseIterable {
    /// Warunki spełnione (reguła się wykonała albo została zaplanowana w podglądzie).
    case matched
    case notMatched
    /// Warunek nie dał się ocenić (brak treści, model niedostępny, brak danych): reguła nie zadziałała.
    case unknown
    /// Warunki spełnione, ale reguła już zadziałała na tej wersji pliku (ochrona przed powtórzeniem).
    case alreadyApplied
}

public struct RuleCheck: Equatable, Sendable, Identifiable {
    public var id: Int64?
    public var timestamp: Date
    public var folderID: UUID
    public var ruleID: UUID
    public var ruleName: String
    public var path: String
    public var modified: Date?
    public var outcome: RuleCheckOutcome
    public var note: String?

    public init(
        id: Int64? = nil, timestamp: Date, folderID: UUID, ruleID: UUID, ruleName: String, path: String, modified: Date? = nil,
        outcome: RuleCheckOutcome, note: String? = nil
    ) {
        self.id = id; self.timestamp = timestamp; self.folderID = folderID; self.ruleID = ruleID; self.ruleName = ruleName
        self.path = path; self.modified = modified; self.outcome = outcome; self.note = note
    }
}
