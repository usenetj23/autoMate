import AutoMateCore
import Foundation

/// Plik konfiguracji może zawierać AppleScript, czyli kod wykonywany z uprawnieniami TCC aplikacji
/// (Kalendarz, Automation). Dlatego musi należeć do bieżącego użytkownika i nie może być
/// zapisywalny przez grupę ani innych — inaczej inny lokalny użytkownik podmieniłby reguły.
public enum ConfigFileSafety {
    /// Opis problemu albo `nil`, gdy plik jest bezpieczny lub nie istnieje (to zgłosi wczytanie).
    public static func problem(atPath path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        if info.st_uid != getuid() {
            return L("plik nie należy do bieżącego użytkownika")
        }
        if info.st_mode & (S_IWGRP | S_IWOTH) != 0 {
            return L("plik jest zapisywalny przez grupę lub innych (chmod go-w)")
        }
        return nil
    }
}
