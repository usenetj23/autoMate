import Foundation

/// Dopisuje linie do pliku logu. Pod launchd stderr trafia do pliku sam (`StandardErrorPath`), ale przy
/// uruchomieniu przez `open` idzie w próżnię, więc GUI pisze wtedy wprost. Porażka zapisu nie przerywa pracy
/// demona: log jest diagnostyką, a błędy akcji i tak idą do `os.Logger`.
public struct DiagnosticLogFile: Sendable {
    private let url: URL

    public init(url: URL) { self.url = url }

    public func append(_ line: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_APPEND: linie nie nachodzą na siebie także przy dwóch piszących (stary proces przy restarcie).
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        let data = Data((line + "\n").utf8)
        data.withUnsafeBytes { buffer in _ = write(descriptor, buffer.baseAddress, buffer.count) }
    }
}

/// Przepuszcza komunikat tylko przy zmianie treści: zepsuty plik zapisywany raz za razem nie zalewa logu tym
/// samym błędem. `nil` (poprawny odczyt) kasuje pamięć, więc ponowny błąd znów jest widoczny.
public final class ChangedMessageFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var last: [String: String] = [:]

    public init() {}

    /// `true`, gdy `message` trzeba zalogować.
    public func shouldLog(_ message: String?, for key: String) -> Bool {
        lock.withLock {
            defer { last[key] = message }
            guard let message else { return false }
            return last[key] != message
        }
    }
}
