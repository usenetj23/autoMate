import Foundation

/// Polecenie dla eNGF (zapora, `io.github.usenetj23.engf.app`), wykonywane jego programem `engfctl`. Dopuszczona jest tylko
/// stała lista: plik wyzwalaczy nie może wyłączyć filtra, wstrzymać ochrony ani zmienić reguł. O tym, co z tej listy wolno,
/// decyduje i tak samo eNGF (Ustawienia, Prywatność i dane: dostęp dla `engfctl`); blokada ruchu (`lockdown/on`) działa zawsze.
public enum EngfCommand {
    /// eNGF filtruje tylko z `/Applications`, więc to jedyne miejsce, z którego uruchamiamy jego program.
    public static let executable = "/Applications/eNGF.app/Contents/Resources/engfctl"
    public static let profilePrefix = "profile/"
    private static let maxProfileLength = 100
    /// `engfctl` czeka na odpowiedź człowieka w eNGF do 90 s i sam kończy; ten limit jest tylko na wypadek zawieszenia.
    public static let answerLimit: Duration = .seconds(100)

    public struct Entry: Sendable, Equatable {
        public let path: String
        public let title: String
        /// Czy po ścieżce następuje nazwa profilu.
        public var takesProfile: Bool { path == EngfCommand.profilePrefix }
    }

    public static let entries: [Entry] = [
        Entry(path: "lockdown/on", title: L("Włącz blokadę ruchu (Lockdown)")),
        Entry(path: "lockdown/off", title: L("Wyłącz blokadę ruchu (Lockdown)")),
        Entry(path: "resume", title: L("Wznów ochronę")),
        Entry(path: "mode/ask", title: L("Tryb: pytaj")),
        Entry(path: "mode/deny", title: L("Tryb: odmawiaj")),
        Entry(path: profilePrefix, title: L("Przełącz profil")),
    ]

    public static func entry(for command: String) -> Entry? {
        entries.first { $0.takesProfile ? command.hasPrefix($0.path) : command == $0.path }
    }

    /// Poprawne polecenie albo `nil`.
    public static func normalize(_ raw: String) -> String? {
        let command = raw.trimmingCharacters(in: .whitespaces)
        guard let entry = entry(for: command) else { return nil }
        guard entry.takesProfile else { return command }
        let name = command.dropFirst(profilePrefix.count).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= maxProfileLength, !name.hasPrefix("-"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return profilePrefix + name
    }

    /// Argumenty `engfctl`; nazwa profilu jest jednym argumentem, bez powłoki.
    public static func arguments(for command: String) -> [String]? {
        guard let command = normalize(command) else { return nil }
        if command.hasPrefix(profilePrefix) { return ["profile", "use", String(command.dropFirst(profilePrefix.count))] }
        if command.hasPrefix("mode/") { return ["mode", "set", String(command.dropFirst("mode/".count))] }
        return command.split(separator: "/").map(String.init)
    }
}
