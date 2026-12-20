import AutoMateCore
import Foundation

/// Skrót z biblioteki Shortcuts: nazwa i (opcjonalnie) identyfikator.
public struct ShortcutInfo: Sendable, Hashable, Codable {
    public let name: String
    public let id: String?

    public init(name: String, id: String?) {
        self.name = name
        self.id = id
    }
}

/// Katalog skrótów z `shortcuts list --show-identifiers` (bez powłoki).
public struct ShortcutCatalog: Sendable {
    private struct ListError: Error, CustomStringConvertible { let description: String }

    private let process: any ProcessRunning

    public init(process: any ProcessRunning = SystemProcessRunner()) {
        self.process = process
    }

    public func list() async throws -> [ShortcutInfo] {
        let result = try await process.run(ProcessRequest(
            executable: "/usr/bin/shortcuts", arguments: ["list", "--show-identifiers"], timeout: .seconds(10)))
        if result.timedOut { throw ListError(description: L("przekroczono limit czasu")) }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ListError(description: L("kod wyjścia \(result.exitCode)") + (detail.isEmpty ? "" : ": \(detail)"))
        }
        return Self.parse(result.stdout)
    }

    /// Każda niepusta linia to `Nazwa (ID)`; identyfikatorem jest ostatnia para nawiasów.
    public static func parse(_ stdout: String) -> [ShortcutInfo] {
        stdout.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasSuffix(")"), let open = line.lastIndex(of: "("), open > line.startIndex {
                let name = line[..<open].trimmingCharacters(in: .whitespaces)
                let id = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
                if !name.isEmpty { return ShortcutInfo(name: name, id: id.isEmpty ? nil : id) }
            }
            return ShortcutInfo(name: line, id: nil)
        }
    }
}
