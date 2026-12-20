import Foundation

/// Liniowa lista migracji na `PRAGMA user_version`, każda w jednej transakcji (połowicznie zastosowana migracja nie istnieje).
/// Baza nowsza niż najnowsza znana migracja daje błąd `newerSchema` zamiast cichej pracy na nieznanym schemacie.
public struct FileHistoryMigration: Sendable {
    public let version: Int
    public let statements: [String]
    public init(version: Int, statements: [String]) {
        self.version = version
        self.statements = statements
    }
}

public enum FileHistoryMigrations {
    public static let all: [FileHistoryMigration] = [
        FileHistoryMigration(version: 1, statements: [
            // Pamięć ścieżek: odcisk i tożsamość (urządzenie + inode) każdej ścieżki, także ścieżek wynikowych akcji (`is_output`),
            // żeby powtórzone zdarzenia FSEvents i zdarzenie dla nowej nazwy nie uruchamiały reguł ponownie.
            // `inode` to UInt64 zapisany jako Int64 (bitowo): najwyższy bit bywa ustawiony i zwykła konwersja wywraca proces.
            """
            CREATE TABLE path_state (
                path TEXT PRIMARY KEY NOT NULL,
                folder_id TEXT NOT NULL,
                size INTEGER, mtime_us INTEGER, entries INTEGER,
                device INTEGER, inode INTEGER,
                is_output INTEGER NOT NULL DEFAULT 0,
                last_seen TEXT NOT NULL
            )
            """,
            "CREATE INDEX path_state_identity ON path_state(device, inode)",
            "CREATE INDEX path_state_folder ON path_state(folder_id)",
            // Kiedy plik (po tożsamości, więc przeżywa zmianę nazwy) ostatnio pasował do reguły: „data ostatniego dopasowania”.
            """
            CREATE TABLE rule_match (
                rule_id TEXT NOT NULL, device INTEGER NOT NULL, inode INTEGER NOT NULL, matched_at TEXT NOT NULL,
                PRIMARY KEY (rule_id, device, inode)
            ) WITHOUT ROWID
            """,
            // Dziennik akcji. Czas zawsze UTC ISO 8601 ze stałą szerokością, więc sortowanie tekstowe = chronologiczne.
            """
            CREATE TABLE history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts TEXT NOT NULL, batch_id TEXT NOT NULL, folder_id TEXT NOT NULL, rule_id TEXT NOT NULL, rule_name TEXT NOT NULL,
                action TEXT NOT NULL, source TEXT NOT NULL, destination TEXT, status TEXT NOT NULL, message TEXT,
                result_device INTEGER, result_inode INTEGER, undoable INTEGER NOT NULL DEFAULT 0, undo_payload TEXT
            )
            """,
            "CREATE INDEX history_ts ON history(ts)",
            "CREATE INDEX history_batch ON history(batch_id)",
            "CREATE INDEX history_source ON history(source)",
            "CREATE INDEX history_destination ON history(destination)",
        ]),
        FileHistoryMigration(version: 2, statements: [
            // Dziennik sprawdzeń: dla każdej reguły oceniającej plik wynik („pasuje”, „nie pasuje”, „nieznane”, „już zadziałała”). Jeden wiersz na
            // wersję pliku (reguła + ścieżka + data modyfikacji), więc ponowne skany niezmienionych plików nie rosną w nieskończoność.
            """
            CREATE TABLE rule_check (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts TEXT NOT NULL, folder_id TEXT NOT NULL, rule_id TEXT NOT NULL, rule_name TEXT NOT NULL,
                path TEXT NOT NULL, mtime_us INTEGER NOT NULL DEFAULT 0, outcome TEXT NOT NULL, note TEXT
            )
            """,
            "CREATE UNIQUE INDEX rule_check_key ON rule_check(rule_id, path, mtime_us)",
            "CREATE INDEX rule_check_folder_ts ON rule_check(folder_id, ts)",
        ]),
        FileHistoryMigration(version: 3, statements: [
            // Bez zmian schematu: wersja 3 oznacza, że kolumny `device` (path_state, rule_match, history.result_device) niosą trwały numer
            // woluminu z UUID (`VolumeIdentifier`), a nie surowy `st_dev`. Przepisanie starych wierszy robi `FileHistoryStore.init`.
        ]),
    ]

    public static var latestVersion: Int { all.last?.version ?? 0 }
}
