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

    /// Najwyżej tyle bajtów ma plik logu; po przekroczeniu zostaje ostatni `keptBytes`.
    public static let maxBytes: off_t = 5 * 1_048_576
    public static let keptBytes: off_t = 1_048_576

    /// Przycina plik na miejscu (nie przez zmianę nazwy): launchd trzyma otwarty deskryptor stderr z `O_APPEND`, więc po przycięciu
    /// dalej dopisuje na nowy koniec tego samego pliku. Zostaje ostatni `keptBytes` od początku pełnej linii.
    public static func trimIfNeeded(_ url: URL, maxBytes: off_t = maxBytes, keptBytes: off_t = keptBytes) {
        let descriptor = open(url.path, O_RDWR)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > maxBytes else { return }
        var tail = [UInt8](repeating: 0, count: Int(keptBytes))
        let count = tail.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, Int(keptBytes), info.st_size - keptBytes) }
        guard count > 0 else { return }
        var kept = Data(tail[0..<count])
        if let newline = kept.firstIndex(of: UInt8(ascii: "\n")) { kept = kept.subdata(in: kept.index(after: newline)..<kept.endIndex) }
        guard ftruncate(descriptor, 0) == 0 else { return }
        kept.withUnsafeBytes { buffer in _ = pwrite(descriptor, buffer.baseAddress, buffer.count, 0) }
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
