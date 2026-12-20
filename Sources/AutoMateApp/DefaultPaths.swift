import Foundation

public enum DefaultPaths {
    private static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/autoMate")
    }

    /// `~/Library/Application Support/autoMate/config.yaml`
    public static var configuration: URL { supportDirectory.appendingPathComponent("config.yaml") }

    /// `~/Library/Application Support/autoMate/triggers.yaml` (plik GUI)
    public static var triggers: URL { supportDirectory.appendingPathComponent("triggers.yaml") }

    /// `~/Library/Application Support/autoMate/state.json`
    public static var state: URL { supportDirectory.appendingPathComponent("state.json") }

    /// `~/Library/Logs/autoMate.log` (stderr demona pod launchd; poza nim GUI dopisuje wprost)
    public static var log: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/autoMate.log")
    }

    /// `/Applications/autoMate.app/Contents/MacOS/automate`: docelowa instalacja. Musi być `/Applications`: MenuBarAgent
    /// w nowszym macOS nie rozpoznaje aplikacji spoza tego katalogu i zdejmuje jej ikonę z paska, gdy menedżer paska
    /// (Dimble) cokolwiek ukrywa (sprawdzone 2026-11-07: z `~/Applications` ikona znikała, z `/Applications` zostaje).
    public static var installedExecutable: URL {
        URL(fileURLWithPath: "/Applications/autoMate.app/Contents/MacOS/automate")
    }

    /// Program dla LaunchAgenta: ten, który właśnie działa. Stała ścieżka zapisałaby agenta wskazującego
    /// nieistniejący plik, gdy aplikacja leży gdzie indziej.
    public static func loginExecutable(running: String?) -> String {
        running ?? installedExecutable.path
    }

    /// `~/Library/LaunchAgents/pl.automate.daemon.plist`
    public static var launchAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/pl.automate.daemon.plist")
    }
}
