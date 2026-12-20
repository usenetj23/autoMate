import AutoMateCore
import Foundation
import SQLite3

public enum FileHistoryError: Error, Equatable, Sendable, CustomStringConvertible {
    case openFailed(String)
    case sqlite(code: Int32, message: String, sql: String)
    /// Baza zapisana przez nowszą wersję programu: nie dotykamy jej, żeby nie zepsuć.
    case newerSchema(found: Int, supported: Int)
    case migrationFailed(version: Int, message: String)

    public var description: String {
        switch self {
        case .openFailed(let message): L("Nie można otworzyć bazy historii: \(message)")
        case .sqlite(let code, let message, let sql): L("Błąd bazy historii (\(code)): \(message) [\(sql.prefix(80))]")
        case .newerSchema(let found, let supported):
            L("Baza historii ma wersję \(found), a ten program obsługuje \(supported): uruchom nowszą wersję autoMate.")
        case .migrationFailed(let version, let message): L("Migracja bazy historii do wersji \(version) nie powiodła się: \(message)")
        }
    }
}

/// Wartość parametru zapytania. Parametry są zawsze wiązane, nigdy sklejane z tekstem zapytania.
enum SQLValue: Equatable {
    case null
    case int(Int64)
    case text(String)

    init(_ value: Int64?) { self = value.map(SQLValue.int) ?? .null }
    init(_ value: String?) { self = value.map(SQLValue.text) ?? .null }
}

struct SQLRow {
    fileprivate let statement: OpaquePointer

    func int(_ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
    }

    func text(_ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL, let raw = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: raw)
    }
}

/// Jedno połączenie z bazą. **Nie jest bezpieczne wątkowo samo w sobie**: właściciel (`FileHistoryStore`) trzyma blokadę na każde
/// wywołanie (równoległy dostęp do SQLite wywracał Forela).
final class SQLiteConnection {
    private var db: OpaquePointer?

    init(path: String) throws {
        // FULLMUTEX jako druga linia obrony; podstawową jest blokada właściciela.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? L("brak pamięci")
            sqlite3_close_v2(db)
            db = nil
            throw FileHistoryError.openFailed(message)
        }
        sqlite3_busy_timeout(db, 5_000)
    }

    deinit { sqlite3_close_v2(db) }

    private func failure(_ sql: String) -> FileHistoryError {
        .sqlite(code: sqlite3_errcode(db), message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "", sql: sql)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure(sql) }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(sql) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)       // SQLITE_TRANSIENT: SQLite kopiuje tekst
        for (index, value) in params.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .null: result = sqlite3_bind_null(statement, position)
            case .int(let number): result = sqlite3_bind_int64(statement, position, number)
            case .text(let text): result = sqlite3_bind_text(statement, position, text, -1, transient)
            }
            guard result == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw failure(sql)
            }
        }
        return statement
    }

    /// Wykonuje zapytanie modyfikujące; zwraca liczbę zmienionych wierszy.
    @discardableResult
    func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure(sql) }
        return Int(sqlite3_changes(db))
    }

    func query<T>(_ sql: String, _ params: [SQLValue] = [], _ map: (SQLRow) throws -> T) throws -> [T] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var out: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: out.append(try map(SQLRow(statement: statement)))
            case SQLITE_DONE: return out
            default: throw failure(sql)
            }
        }
    }

    func scalar(_ sql: String, _ params: [SQLValue] = []) throws -> Int64? {
        try query(sql, params) { $0.int(0) }.first ?? nil
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(db) }

    var userVersion: Int {
        get throws { Int(try scalar("PRAGMA user_version") ?? 0) }
    }

    func setUserVersion(_ version: Int) throws { try execute("PRAGMA user_version = \(version)") }

    /// Transakcja z natychmiastową blokadą zapisu; błąd w środku wycofuje wszystko.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
