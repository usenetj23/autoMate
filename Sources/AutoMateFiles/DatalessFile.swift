import Foundation

/// Plik iCloud Drive / File Provider, którego treść nie leży na dysku (`SF_DATALESS`). Samo otwarcie do odczytu pobiera go
/// z chmury: dla reguł oznaczałoby to ściąganie całego folderu przy każdym sprawdzeniu treści, EXIF czy duplikatów. Takie dane
/// zostają „nieznane”, dopóki użytkownik sam nie pobierze pliku.
public enum DatalessFile {
    static let flag = UInt32(SF_DATALESS)

    public static func isDataless(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & flag != 0
    }
}
