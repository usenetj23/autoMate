import Foundation

/// Błąd skanowania Bluetooth LE z komunikatem dla użytkownika.
struct BLEScanError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
