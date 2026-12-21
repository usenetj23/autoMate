import Foundation

/// Pamięć ścieżek, daty dopasowań reguł i dziennik akcji w jednej bazie SQLite.
///
/// Wszystkie wywołania idą przez jedną blokadę i jedno połączenie (równoległy dostęp do SQLite wywracał Forela). Zapytania mają
/// zawsze wiązane parametry. Plik bazy ma uprawnienia 0600, bo zawiera ścieżki plików użytkownika.
public final class FileHistoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: SQLiteConnection

    /// `path` to plik bazy albo `:memory:` (testy). Brakujący katalog jest tworzony z uprawnieniami 0700.
    public init(path: String, migrations: [FileHistoryMigration] = FileHistoryMigrations.all) throws {
        if path != ":memory:" {
            let directory = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        connection = try SQLiteConnection(path: path)
        if path != ":memory:" {
            chmod(path, 0o600)
            try? connection.execute("PRAGMA journal_mode = WAL")
            // W WAL wystarczy: baza zostaje spójna także po awarii, a zapis nie czeka na fsync przy każdym sprawdzeniu reguły
            // (przegląd folderu to setki zapisów). Zanik zasilania może zabrać tylko ostatnie wpisy dziennika.
            try? connection.execute("PRAGMA synchronous = NORMAL")
        }
        try rekeyLegacyDevicesIfNeeded(migrations)
        try migrate(migrations)
    }

    /// Baza sprzed wersji 3 trzyma surowe `st_dev`, które po restarcie systemu przestają pasować do tych samych plików. Przepisuje je na
    /// trwałe numery woluminów, ale tylko dla dysków zamontowanych teraz (numeru nieznanego dysku nie da się zgadnąć). Idempotentne.
    private func rekeyLegacyDevicesIfNeeded(_ migrations: [FileHistoryMigration]) throws {
        let current = try connection.userVersion
        guard current >= 1, current < 3, (migrations.map(\.version).max() ?? 0) >= 3 else { return }
        let map = VolumeIdentifier.mountedDeviceMap()
        try connection.transaction {
            for (raw, stable) in map where raw != stable {
                _ = try connection.run("UPDATE path_state SET device = ? WHERE device = ?", [.int(stable), .int(raw)])
                _ = try connection.run("UPDATE OR IGNORE rule_match SET device = ? WHERE device = ?", [.int(stable), .int(raw)])
                _ = try connection.run("DELETE FROM rule_match WHERE device = ?", [.int(raw)])
                _ = try connection.run("UPDATE history SET result_device = ? WHERE result_device = ?", [.int(stable), .int(raw)])
            }
        }
    }

    private func migrate(_ migrations: [FileHistoryMigration]) throws {
        let current = try connection.userVersion
        let latest = migrations.map(\.version).max() ?? 0
        if current > latest { throw FileHistoryError.newerSchema(found: current, supported: latest) }
        for migration in migrations.sorted(by: { $0.version < $1.version }) where migration.version > current {
            do {
                try connection.transaction {
                    for statement in migration.statements { try connection.execute(statement) }
                    try connection.setUserVersion(migration.version)
                }
            } catch {
                throw FileHistoryError.migrationFailed(version: migration.version, message: "\(error)")
            }
        }
    }

    public var schemaVersion: Int { get throws { try lock.withLock { try connection.userVersion } } }

    // MARK: - Pamięć ścieżek

    /// Zapisuje albo nadpisuje wpis o ścieżce.
    public func remember(_ record: PathRecord) throws {
        _ = try lock.withLock {
            try connection.run("""
                INSERT INTO path_state (path, folder_id, size, mtime_us, entries, device, inode, is_output, last_seen)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET folder_id = excluded.folder_id, size = excluded.size, mtime_us = excluded.mtime_us,
                    entries = excluded.entries, device = excluded.device, inode = excluded.inode, is_output = excluded.is_output,
                    last_seen = excluded.last_seen
                """, [
                .text(record.path), .text(record.folderID.uuidString), SQLValue(record.fingerprint?.size),
                SQLValue(record.fingerprint?.modifiedMicroseconds), SQLValue(record.fingerprint?.entries.map(Int64.init)),
                SQLValue(record.identity?.device), SQLValue(record.identity?.storedInode), .int(record.isOutput ? 1 : 0),
                .text(FileHistoryDates.format(record.lastSeen)),
            ])
        }
    }

    private static let pathColumns = "path, folder_id, size, mtime_us, entries, device, inode, is_output, last_seen"

    private static func pathRecord(_ row: SQLRow) -> PathRecord? {
        guard let path = row.text(0), let folder = row.text(1).flatMap(UUID.init(uuidString:)),
              let seen = row.text(8).flatMap(FileHistoryDates.parse) else { return nil }
        let fingerprint: FileFingerprint? = row.int(2).flatMap { size in
            row.int(3).map { FileFingerprint(size: size, modifiedMicroseconds: $0, entries: row.int(4).map(Int.init)) }
        }
        let identity: FileIdentity? = row.int(5).flatMap { device in row.int(6).map { FileIdentity(device: device, storedInode: $0) } }
        return PathRecord(path: path, folderID: folder, fingerprint: fingerprint, identity: identity, isOutput: row.int(7) == 1, lastSeen: seen)
    }

    public func pathRecord(_ path: String) throws -> PathRecord? {
        try lock.withLock {
            try connection.query("SELECT \(Self.pathColumns) FROM path_state WHERE path = ?", [.text(path)], Self.pathRecord).first ?? nil
        }
    }

    /// Wszystkie ścieżki o tej tożsamości (twarde dowiązania mogą dać więcej niż jedną).
    public func pathRecords(for identity: FileIdentity) throws -> [PathRecord] {
        try lock.withLock {
            try connection.query(
                "SELECT \(Self.pathColumns) FROM path_state WHERE device = ? AND inode = ? ORDER BY path",
                [.int(identity.device), .int(identity.storedInode)], Self.pathRecord).compactMap { $0 }
        }
    }

    /// Spójna kopia całej bazy w nowym pliku (`VACUUM INTO`); działa obok zapisującego demona (WAL).
    public func writeSnapshot(to path: String) throws {
        _ = try lock.withLock { try connection.run("VACUUM INTO ?", [.text(path)]) }
    }

    @discardableResult
    public func forgetPath(_ path: String) throws -> Bool {
        try lock.withLock { try connection.run("DELETE FROM path_state WHERE path = ?", [.text(path)]) > 0 }
    }

    /// Plik poszedł do Kosza albo został usunięty: znika wpis ścieżki i, gdy żadna inna ścieżka nie ma tej tożsamości (twarde
    /// dowiązania), także pamięć „reguła już zadziałała”. Na FAT/exFAT system wydaje ten sam numer pliku nowemu plikowi, a zdjęcie
    /// z aparatu ma zachowaną datę modyfikacji: bez tego nowy plik uchodziłby za już obsłużony.
    @discardableResult
    public func forgetRemovedFile(_ path: String, identity known: FileIdentity? = nil) throws -> Bool {
        try lock.withLock {
            try connection.transaction {
                // Tożsamość odczytana przed usunięciem ma pierwszeństwo: plik widziany pierwszy raz nie ma jeszcze wpisu ścieżki.
                let stored = try connection.query(
                    "SELECT device, inode FROM path_state WHERE path = ?", [.text(path)]) { row -> (Int64, Int64)? in
                        guard let device = row.int(0), let inode = row.int(1) else { return nil }
                        return (device, inode)
                    }.first ?? nil
                let identity = known.map { ($0.device, $0.storedInode) } ?? stored
                let removed = try connection.run("DELETE FROM path_state WHERE path = ?", [.text(path)]) > 0
                if let (device, inode) = identity {
                    _ = try connection.run("""
                        DELETE FROM rule_match WHERE device = ? AND inode = ? AND NOT EXISTS (
                            SELECT 1 FROM path_state p WHERE p.device = ? AND p.inode = ?)
                        """, [.int(device), .int(inode), .int(device), .int(inode)])
                }
                return removed
            }
        }
    }

    /// Przenosi wpis na nową ścieżkę (rozpoznana zmiana nazwy lub przeniesienie): tożsamość i odcisk zostają.
    @discardableResult
    public func movePath(from old: String, to new: String) throws -> Bool {
        try lock.withLock {
            try connection.transaction {
                _ = try connection.run("DELETE FROM path_state WHERE path = ?", [.text(new)])
                return try connection.run("UPDATE path_state SET path = ? WHERE path = ?", [.text(new), .text(old)]) > 0
            }
        }
    }

    @discardableResult
    public func forgetPaths(inFolder folderID: UUID) throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM path_state WHERE folder_id = ?", [.text(folderID.uuidString)]) }
    }

    /// Czyszczenie: wpisy, których nie widziano od `date` (usunięte pliki, odłączone dyski po długim czasie).
    @discardableResult
    public func purgePaths(notSeenSince date: Date) throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM path_state WHERE last_seen < ?", [.text(FileHistoryDates.format(date))]) }
    }

    public func pathCount() throws -> Int {
        try lock.withLock { Int(try connection.scalar("SELECT COUNT(*) FROM path_state") ?? 0) }
    }

    // MARK: - Dopasowania reguł

    public func dateLastMatched(rule: UUID, identity: FileIdentity) throws -> Date? {
        try lock.withLock {
            let text = try connection.query(
                "SELECT matched_at FROM rule_match WHERE rule_id = ? AND device = ? AND inode = ?",
                [.text(rule.uuidString), .int(identity.device), .int(identity.storedInode)]) { $0.text(0) }.first ?? nil
            return text.flatMap(FileHistoryDates.parse)
        }
    }

    public func setMatched(rule: UUID, identity: FileIdentity, at date: Date) throws {
        _ = try lock.withLock {
            try connection.run("""
                INSERT INTO rule_match (rule_id, device, inode, matched_at) VALUES (?, ?, ?, ?)
                ON CONFLICT(rule_id, device, inode) DO UPDATE SET matched_at = excluded.matched_at
                """, [.text(rule.uuidString), .int(identity.device), .int(identity.storedInode), .text(FileHistoryDates.format(date))])
        }
    }

    /// Dopasowania pliku przechodzą na jego nową tożsamość (przeniesienie między dyskami = kopia + usunięcie).
    public func copyMatches(from old: FileIdentity, to new: FileIdentity) throws {
        _ = try lock.withLock {
            try connection.run("""
                INSERT INTO rule_match (rule_id, device, inode, matched_at)
                SELECT rule_id, ?, ?, matched_at FROM rule_match WHERE device = ? AND inode = ?
                ON CONFLICT(rule_id, device, inode) DO UPDATE SET matched_at = excluded.matched_at
                """, [.int(new.device), .int(new.storedInode), .int(old.device), .int(old.storedInode)])
        }
    }

    @discardableResult
    public func forgetMatches(rule: UUID) throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM rule_match WHERE rule_id = ?", [.text(rule.uuidString)]) }
    }

    // MARK: - Dziennik sprawdzeń reguł

    private var checkInserts = 0
    static let maxChecks = 20_000

    /// Zapisuje wynik sprawdzenia; ta sama reguła na tej samej wersji pliku (ścieżka + modyfikacja) aktualizuje jeden wiersz.
    public func recordCheck(_ check: RuleCheck) throws {
        try lock.withLock {
            let mtime = Int64((check.modified?.timeIntervalSince1970 ?? 0) * 1_000_000)
            try connection.run("""
                INSERT INTO rule_check (ts, folder_id, rule_id, rule_name, path, mtime_us, outcome, note) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(rule_id, path, mtime_us) DO UPDATE SET ts = excluded.ts, rule_name = excluded.rule_name,
                    outcome = excluded.outcome, note = excluded.note
                """, [.text(FileHistoryDates.format(check.timestamp)), .text(check.folderID.uuidString), .text(check.ruleID.uuidString), .text(check.ruleName),
                      .text(check.path), .int(mtime), .text(check.outcome.rawValue), SQLValue(check.note)])
            checkInserts += 1
            if checkInserts % 500 == 0 {                                                      // okresowe przycinanie do najnowszych
                try connection.run("DELETE FROM rule_check WHERE id NOT IN (SELECT id FROM rule_check ORDER BY ts DESC, id DESC LIMIT ?)", [.int(Int64(Self.maxChecks))])
            }
        }
    }

    /// Sprawdzenia od najnowszego; `outcome == nil` = wszystkie.
    public func checks(folderID: UUID? = nil, outcome: RuleCheckOutcome? = nil, limit: Int = 300, offset: Int = 0) throws -> [RuleCheck] {
        var clauses: [String] = []
        var params: [SQLValue] = []
        if let folderID { clauses.append("folder_id = ?"); params.append(.text(folderID.uuidString)) }
        if let outcome { clauses.append("outcome = ?"); params.append(.text(outcome.rawValue)) }
        let clause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        return try lock.withLock {
            try connection.query("""
                SELECT id, ts, folder_id, rule_id, rule_name, path, mtime_us, outcome, note FROM rule_check\(clause)
                ORDER BY ts DESC, id DESC LIMIT ? OFFSET ?
                """, params + [.int(Int64(limit)), .int(Int64(offset))]) { row -> RuleCheck? in
                guard let id = row.int(0), let stamp = row.text(1).flatMap(FileHistoryDates.parse), let folder = row.text(2).flatMap(UUID.init(uuidString:)),
                      let rule = row.text(3).flatMap(UUID.init(uuidString:)), let name = row.text(4), let path = row.text(5),
                      let outcome = row.text(7).flatMap(RuleCheckOutcome.init(rawValue:)) else { return nil }
                let mtime = row.int(6) ?? 0
                return RuleCheck(id: id, timestamp: stamp, folderID: folder, ruleID: rule, ruleName: name, path: path,
                                 modified: mtime == 0 ? nil : Date(timeIntervalSince1970: Double(mtime) / 1_000_000), outcome: outcome, note: row.text(8))
            }.compactMap { $0 }
        }
    }

    @discardableResult
    public func clearChecks(folderID: UUID? = nil) throws -> Int {
        try lock.withLock {
            if let folderID { return try connection.run("DELETE FROM rule_check WHERE folder_id = ?", [.text(folderID.uuidString)]) }
            return try connection.run("DELETE FROM rule_check")
        }
    }

    // MARK: - Dziennik

    @discardableResult
    public func append(_ entry: HistoryEntry) throws -> Int64 {
        try lock.withLock {
            try connection.run("""
                INSERT INTO history (ts, batch_id, folder_id, rule_id, rule_name, action, source, destination, status, message,
                    result_device, result_inode, undoable, undo_payload)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                .text(FileHistoryDates.format(entry.timestamp)), .text(entry.batchID.uuidString), .text(entry.folderID.uuidString),
                .text(entry.ruleID.uuidString), .text(entry.ruleName), .text(entry.action), .text(entry.sourcePath),
                SQLValue(entry.destinationPath), .text(entry.status.rawValue), SQLValue(entry.message),
                SQLValue(entry.resultIdentity?.device), SQLValue(entry.resultIdentity?.storedInode),
                .int(entry.undoable ? 1 : 0), SQLValue(entry.undoPayload),
            ])
            return connection.lastInsertRowID
        }
    }

    private static let historyColumns = """
        id, ts, batch_id, folder_id, rule_id, rule_name, action, source, destination, status, message, result_device, result_inode,
        undoable, undo_payload
        """

    private static func entry(_ row: SQLRow) -> HistoryEntry? {
        guard let id = row.int(0), let stamp = row.text(1).flatMap(FileHistoryDates.parse), let batch = row.text(2).flatMap(UUID.init(uuidString:)),
              let folder = row.text(3).flatMap(UUID.init(uuidString:)), let rule = row.text(4).flatMap(UUID.init(uuidString:)),
              let name = row.text(5), let action = row.text(6), let source = row.text(7),
              let status = row.text(9).flatMap(HistoryStatus.init(rawValue:)) else { return nil }
        let identity: FileIdentity? = row.int(11).flatMap { d in row.int(12).map { FileIdentity(device: d, storedInode: $0) } }
        return HistoryEntry(
            id: id, timestamp: stamp, batchID: batch, folderID: folder, ruleID: rule, ruleName: name, action: action, sourcePath: source,
            destinationPath: row.text(8), status: status, message: row.text(10), resultIdentity: identity, undoable: row.int(13) == 1,
            undoPayload: row.text(14))
    }

    private static func whereClause(_ filter: HistoryFilter) -> (String, [SQLValue]) {
        var clauses: [String] = []
        var params: [SQLValue] = []
        if let id = filter.folderID { clauses.append("folder_id = ?"); params.append(.text(id.uuidString)) }
        if let id = filter.ruleID { clauses.append("rule_id = ?"); params.append(.text(id.uuidString)) }
        if let status = filter.status { clauses.append("status = ?"); params.append(.text(status.rawValue)) }
        if let id = filter.batchID { clauses.append("batch_id = ?"); params.append(.text(id.uuidString)) }
        if let path = filter.path { clauses.append("(source = ? OR destination = ?)"); params += [.text(path), .text(path)] }
        if let date = filter.since { clauses.append("ts >= ?"); params.append(.text(FileHistoryDates.format(date))) }
        if let date = filter.until { clauses.append("ts < ?"); params.append(.text(FileHistoryDates.format(date))) }
        return (clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND "), params)
    }

    /// Od najnowszego; remisy czasu rozstrzyga `id`.
    public func entries(_ filter: HistoryFilter = HistoryFilter(), limit: Int = 200, offset: Int = 0) throws -> [HistoryEntry] {
        let (clause, params) = Self.whereClause(filter)
        return try lock.withLock {
            try connection.query(
                "SELECT \(Self.historyColumns) FROM history\(clause) ORDER BY ts DESC, id DESC LIMIT ? OFFSET ?",
                params + [.int(Int64(max(0, limit))), .int(Int64(max(0, offset)))], Self.entry).compactMap { $0 }
        }
    }

    public func entry(id: Int64) throws -> HistoryEntry? {
        try lock.withLock {
            try connection.query("SELECT \(Self.historyColumns) FROM history WHERE id = ?", [.int(id)], Self.entry).first ?? nil
        }
    }

    /// Wpisy jednej partii od najnowszego (cofanie idzie w tej kolejności).
    public func batch(_ id: UUID) throws -> [HistoryEntry] {
        try entries(HistoryFilter(batchID: id), limit: 10_000)
    }

    public func count(_ filter: HistoryFilter = HistoryFilter()) throws -> Int {
        let (clause, params) = Self.whereClause(filter)
        return try lock.withLock { Int(try connection.scalar("SELECT COUNT(*) FROM history\(clause)", params) ?? 0) }
    }

    /// Oznacza wpis jako cofnięty; `false`, gdy go nie ma albo nie da się go cofnąć (już cofnięty, nie `applied`, nie cofalny).
    @discardableResult
    public func markUndone(id: Int64, message: String? = nil) throws -> Bool {
        try lock.withLock {
            try connection.run("""
                UPDATE history SET status = 'undone', undoable = 0, message = COALESCE(?, message)
                WHERE id = ? AND status = 'applied' AND undoable = 1
                """, [SQLValue(message), .int(id)]) > 0
        }
    }

    // MARK: - Czyszczenie

    @discardableResult
    public func purgeHistory(olderThan date: Date) throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM history WHERE ts < ?", [.text(FileHistoryDates.format(date))]) }
    }

    /// Zostawia `count` najnowszych wpisów.
    @discardableResult
    public func pruneHistory(keepingNewest count: Int) throws -> Int {
        try lock.withLock {
            try connection.run("""
                DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY ts DESC, id DESC LIMIT ?)
                """, [.int(Int64(max(0, count)))])
        }
    }

    @discardableResult
    public func clearHistory() throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM history") }
    }

    // MARK: - Retencja (używa `FileHistoryRetention.applyRetention`)

    /// Wpisy starsze niż `cutoff` (tekst UTC jak w bazie), z wyjątkiem `keepingNewest` najnowszych.
    func deleteHistory(olderThan cutoff: String, keepingNewest count: Int) throws -> Int {
        try lock.withLock {
            try connection.run("""
                DELETE FROM history WHERE ts < ? AND id NOT IN (SELECT id FROM history ORDER BY ts DESC, id DESC LIMIT ?)
                """, [.text(cutoff), .int(Int64(max(0, count)))])
        }
    }

    /// Daty dopasowań plików, których nie zna już pamięć ścieżek (usunięte), starsze niż `cutoff`.
    func deleteOrphanMatches(olderThan cutoff: String) throws -> Int {
        try lock.withLock {
            try connection.run("""
                DELETE FROM rule_match WHERE matched_at < ? AND NOT EXISTS (
                    SELECT 1 FROM path_state p WHERE p.device = rule_match.device AND p.inode = rule_match.inode)
                """, [.text(cutoff)])
        }
    }

    /// Historia wywołań starsza niż `cutoff`.
    func deleteChecks(olderThan cutoff: String) throws -> Int {
        try lock.withLock { try connection.run("DELETE FROM rule_check WHERE ts < ?", [.text(cutoff)]) }
    }

    /// `DELETE` tylko zwalnia strony; checkpoint WAL i `VACUUM` zmniejszają plik na dysku.
    func compact() throws {
        try lock.withLock {
            try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            try connection.execute("VACUUM")
            try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }
}
