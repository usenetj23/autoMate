import Foundation
import SQLite3
import AutoMateCore

/// Czyta `~/Library/Messages/chat.db` tylko do odczytu (połączenie na każde wywołanie: rzadkie i tanie).
/// Brak zgody (Pełny dostęp do dysku) system zgłasza jako odmowę otwarcia pliku, brak pliku — jako jego nieistnienie.
public struct SystemMessagesProvider: MessagesProviding {
    public static let defaultPath = ("~/Library/Messages/chat.db" as NSString).expandingTildeInPath
    public static let defaultBatchLimit = 200
    private let path: String
    private let batchLimit: Int

    public init(path: String = SystemMessagesProvider.defaultPath, batchLimit: Int = SystemMessagesProvider.defaultBatchLimit) {
        self.path = path
        self.batchLimit = max(1, batchLimit)
    }

    private func open() throws -> OpaquePointer {
        let probe = Darwin.open(path, O_RDONLY)
        if probe < 0 { throw errno == ENOENT || errno == ENOTDIR ? SourceError.unavailable(L("brak bazy wiadomości")) : SourceError.denied(.fullDiskAccess) }
        Darwin.close(probe)
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            let code = db.map { sqlite3_extended_errcode($0) } ?? SQLITE_CANTOPEN
            sqlite3_close(db)
            throw code == SQLITE_AUTH || code == SQLITE_PERM ? SourceError.denied(.fullDiskAccess) : SourceError.unavailable(L("nie można otworzyć bazy wiadomości"))
        }
        sqlite3_busy_timeout(db, 1_000)
        return db
    }

    public func latestRowID() throws -> Int64 {
        let db = try open()
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(ROWID), 0) FROM message", -1, &statement, nil) == SQLITE_OK else { throw schemaError(db) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw schemaError(db) }
        return sqlite3_column_int64(statement, 0)
    }

    public func incoming(after rowID: Int64) throws -> MessageBatch {
        let db = try open()
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = """
            SELECT m.ROWID, m.text, m.attributedBody, h.id FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID > ? AND m.is_from_me = 0 AND m.item_type = 0 AND m.associated_message_type = 0
            ORDER BY m.ROWID LIMIT \(batchLimit)
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw schemaError(db) }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, rowID)
        var result: [IncomingMessage] = []
        var scanned = rowID
        var rows = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            rows += 1
            // Znacznik idzie także przez wiersze bez tekstu (sam załącznik): inaczej pełna partia takich wierszy zatrzymałaby źródło.
            scanned = max(scanned, sqlite3_column_int64(statement, 0))
            let column = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            var body: Data?
            if let blob = sqlite3_column_blob(statement, 2) { body = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 2))) }
            guard let text = MessageBody.text(column: column, attributedBody: body) else { continue }
            let sender = sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? ""
            result.append(IncomingMessage(rowID: sqlite3_column_int64(statement, 0), sender: sender, text: text))
        }
        return MessageBatch(messages: result, scannedThrough: scanned, isComplete: rows < batchLimit)
    }

    private func schemaError(_ db: OpaquePointer) -> SourceError {
        let code = sqlite3_extended_errcode(db)
        return code == SQLITE_AUTH || code == SQLITE_PERM ? .denied(.fullDiskAccess) : .unavailable(L("nieznany układ bazy wiadomości"))
    }
}
