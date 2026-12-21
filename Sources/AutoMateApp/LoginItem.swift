import AutoMateCore
import Foundation

public enum LoginItemError: Error, Equatable, LocalizedError {
    /// Ścieżka (programu lub logu) nie zaczyna się od `/`; launchd nie rozwija `~`.
    case pathMustBeAbsolute(String)
    /// Program działa z miejsca, które zniknie (obraz dysku, translokacja Gatekeepera, folder tymczasowy): agent wskazywałby
    /// nieistniejący plik albo cudzą kopię zamontowaną pod tą samą ścieżką.
    case ephemeralLocation(String)

    public var errorDescription: String? {
        switch self {
        case .pathMustBeAbsolute(let path): L("ścieżka musi być bezwzględna: \(path)")
        case .ephemeralLocation: L("autoMate działa z obrazu dysku albo z folderu tymczasowego. Przenieś aplikację do folderu Aplikacje i uruchom ją stamtąd.")
        }
    }
}

/// Start przy logowaniu przez LaunchAgent. Zapisuje i usuwa wyłącznie plik plist;
/// **nie woła `launchctl`**, więc zmiana działa od następnego logowania,
/// a wyłączenie nie zabija bieżącego procesu.
public struct LoginItem: Sendable {
    private let plistURL: URL
    private let executablePath: String
    private let logPath: String

    public init(plistURL: URL, executablePath: String, logPath: String) {
        self.plistURL = plistURL
        self.executablePath = executablePath
        self.logPath = logPath
    }

    /// Włączony dla **tej** kopii programu: agent istnieje i uruchamia ten plik wykonywalny (agent innej kopii to „wyłączony”, a
    /// przełącznik go przepisze).
    public var isEnabled: Bool { registeredExecutable == executablePath }

    /// Program, który uruchamia zapisany agent (`nil`, gdy agenta nie ma albo jest nieczytelny).
    public var registeredExecutable: String? {
        guard let data = try? Data(contentsOf: plistURL),
              let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (dictionary["ProgramArguments"] as? [String])?.first
    }

    /// Folder tymczasowy (translokacja macOS, obraz dysku, `/tmp`): stąd nie da się zapisać startu przy logowaniu,
    /// a zgody i ustawienia trafiają do kopii, której po zamknięciu już nie będzie.
    public static func isEphemeral(_ path: String) -> Bool {
        path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") || path.hasPrefix("/private/var/folders/")
            || path.hasPrefix("/var/folders/") || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/")
    }

    public func enable() throws {
        if Self.isEphemeral(executablePath) { throw LoginItemError.ephemeralLocation(executablePath) }
        // Najpierw walidacja (w `plistData`), potem dopiero dotykamy dysku.
        let data = try plistData()
        try AtomicFileWriter.write(data, to: plistURL, mode: 0o644)
    }

    public func disable() throws {
        do {
            try FileManager.default.removeItem(at: plistURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // Już wyłączone.
        }
    }

    public func plistData() throws -> Data {
        for path in [executablePath, logPath] where !path.hasPrefix("/") {
            throw LoginItemError.pathMustBeAbsolute(path)
        }
        let dictionary: [String: Any] = [
            "Label": "pl.automate.daemon",
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            // Tylko po awarii: błąd konfiguracji nie wpada w pętlę restartów.
            "KeepAlive": ["Crashed": true],
            "ProcessType": "Interactive",
            "StandardErrorPath": logPath,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }
}
