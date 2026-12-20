import Foundation

/// Trwała tożsamość dysków: `nazwa → UUID` w pliku JSON. Pierwsza tożsamość pod daną nazwą wygrywa —
/// obcy dysk nie może jej przejąć; `nil`/pusty zestaw znaczy „nic nie wiemy”.
public struct VolumeIdentityStore: Sendable {
    private let url: URL

    public init(url: URL) { self.url = url }

    /// Brak pliku albo uszkodzony JSON → pusty zestaw; nigdy nie rzuca.
    public func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Jak `load`, ale zepsuty plik to błąd, a nie „nic nie wiemy”: zapis nie może po cichu zastąpić całej listy jednym wpisem.
    private func loadStrict() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: try Data(contentsOf: url))
    }

    /// Nowa nazwa: zapis i `true`. Znana z tym samym UUID: bez zapisu, `true`. Inny UUID: odmowa bez zmian.
    @discardableResult
    public func remember(name: String, uuid: String) throws -> Bool {
        var identities = try loadStrict()
        if let known = identities[name] {
            if known == uuid { return true }
            return false
        }
        identities[name] = uuid
        try save(identities)
        return true
    }

    /// Usunięcie wpisu; nieznana nazwa nic nie robi i nie dotyka pliku.
    public func forget(name: String) throws {
        var identities = try loadStrict()
        guard identities[name] != nil else { return }
        identities[name] = nil
        try save(identities)
    }

    private func save(_ identities: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try AtomicFileWriter.write(try encoder.encode(identities), to: url)
    }
}
