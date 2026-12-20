import CoreGraphics
import Foundation

/// Stan blokady ekranu bieżącej sesji; bez sesji graficznej słownika nie ma, więc „nie zablokowany”.
enum ScreenLockState {
    @Sendable static func isLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }
}
