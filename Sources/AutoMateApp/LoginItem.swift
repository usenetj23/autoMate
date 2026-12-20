import Foundation

public enum LoginItemError: Error, Equatable {
    /// Ścieżka (programu lub logu) nie zaczyna się od `/`; launchd nie rozwija `~`.
    case pathMustBeAbsolute(String)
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

    public var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    public func enable() throws {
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
