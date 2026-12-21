import Foundation
import Testing
@testable import AutoMateApp

@Suite("LoginItem")
struct LoginItemTests {
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private let executable = "/Users/x/Applications/autoMate.app/Contents/MacOS/automate"
    private let log = "/Users/x/Library/Logs/autoMate.log"

    @Test("plist ma dokładne wartości i bezwzględne ścieżki")
    func plistContents() throws {
        let item = LoginItem(plistURL: URL(fileURLWithPath: "/tmp/unused.plist"), executablePath: executable, logPath: log)
        let object = try PropertyListSerialization.propertyList(from: item.plistData(), format: nil)
        let dict = try #require(object as? [String: Any])
        #expect(dict["Label"] as? String == "pl.automate.daemon")
        #expect(dict["ProgramArguments"] as? [String] == [executable])
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect((dict["KeepAlive"] as? [String: Bool]) == ["Crashed": true])
        #expect(dict["ProcessType"] as? String == "Interactive")
        #expect(dict["StandardErrorPath"] as? String == log)
        #expect((dict["ProgramArguments"] as? [String])?.first?.hasPrefix("/") == true)
        #expect((dict["StandardErrorPath"] as? String)?.hasPrefix("/") == true)
    }

    @Test("agent wskazujący inną kopię programu nie jest „włączony” dla tej kopii")
    func anAgentForAnotherCopyIsNotEnabled() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("pl.automate.daemon.plist")
            try LoginItem(plistURL: url, executablePath: "/Volumes/autoMate/autoMate.app/Contents/MacOS/automate", logPath: log).plistData()
                .write(to: url)
            let item = LoginItem(plistURL: url, executablePath: executable, logPath: log)
            #expect(!item.isEnabled && item.registeredExecutable == "/Volumes/autoMate/autoMate.app/Contents/MacOS/automate")
            try item.enable()                                                                   // przełącznik naprawia wskazanie
            #expect(item.isEnabled)
        }
    }

    @Test("kopia uruchomiona z obrazu dysku albo po translokacji nie zapisuje agenta", arguments: [
        "/private/var/folders/ab/cd/T/AppTranslocation/1234/d/autoMate.app/Contents/MacOS/automate",
        "/Volumes/autoMate 0.2/autoMate.app/Contents/MacOS/automate",
    ])
    func anEphemeralLocationIsRefused(path: String) throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("pl.automate.daemon.plist")
            let item = LoginItem(plistURL: url, executablePath: path, logPath: log)
            #expect(throws: LoginItemError.ephemeralLocation(path)) { try item.enable() }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("enable i disable przełączają plik")
    func enableDisableTogglesFile() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("LaunchAgents/pl.automate.daemon.plist")
            let item = LoginItem(plistURL: url, executablePath: executable, logPath: log)
            #expect(!item.isEnabled)
            try item.enable()
            #expect(item.isEnabled)
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o644)
            try item.enable()
            #expect(item.isEnabled)
            try item.disable()
            #expect(!item.isEnabled)
            try item.disable()
        }
    }

    @Test("start przy logowaniu wskazuje działający plik wykonywalny; bez niego domyślną instalację")
    func loginExecutableFollowsRunningApp() {
        #expect(DefaultPaths.loginExecutable(running: "/inne/autoMate.app/Contents/MacOS/automate")
            == "/inne/autoMate.app/Contents/MacOS/automate")
        #expect(DefaultPaths.loginExecutable(running: nil) == DefaultPaths.installedExecutable.path)
    }

    @Test("ścieżki muszą być bezwzględne")
    func executablePathMustBeAbsolute() throws {
        try withDirectory { dir in
            let url = dir.appendingPathComponent("a.plist")
            let bad = LoginItem(plistURL: url, executablePath: "~/x", logPath: log)
            #expect(throws: LoginItemError.self) { try bad.plistData() }
            #expect(throws: LoginItemError.self) { try bad.enable() }
            let badLog = LoginItem(plistURL: url, executablePath: executable, logPath: "log")
            #expect(throws: LoginItemError.self) { try badLog.plistData() }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}
